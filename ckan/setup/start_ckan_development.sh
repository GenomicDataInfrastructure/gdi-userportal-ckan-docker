#!/bin/bash

# SPDX-FileCopyrightText: 2006-2024 Open Knowledge Foundation and contributors
#
# SPDX-License-Identifier: AGPL-3.0-only

# Set debug to true
echo "Enabling debug mode"
ckan config-tool $CKAN_INI -s DEFAULT "debug = true"

# Set up the Secret key used by Beaker and Flask
# This can be overriden using a CKAN___BEAKER__SESSION__SECRET env var
if grep -qE "SECRET_KEY ?= ?$" ckan.ini
then
    echo "Setting SECRET_KEY in ini file"
    ckan config-tool $CKAN_INI "SECRET_KEY=$(python3 -c 'import secrets; print(secrets.token_urlsafe())')"
    ckan config-tool $CKAN_INI "WTF_CSRF_SECRET_KEY=$(python3 -c 'import secrets; print(secrets.token_urlsafe())')"
    JWT_SECRET=$(python3 -c 'import secrets; print("string:" + secrets.token_urlsafe())')
    ckan config-tool $CKAN_INI "api_token.jwt.encode.secret=${JWT_SECRET}"
    ckan config-tool $CKAN_INI "api_token.jwt.decode.secret=${JWT_SECRET}"
fi

if [[ -n "${CKANEXT_FAIRDATAPOINT_BIOPORTAL_API_KEY:-}" ]]
then
    echo "Adding bioportal_api_key to ini file."
    ckan config-tool $CKAN_INI "ckanext.fairdatapoint.bioportal_api_key=${CKANEXT_FAIRDATAPOINT_BIOPORTAL_API_KEY}"
fi

# Update the plugins setting in the ini file with the values defined in the env var
echo "Loading the following plugins: $CKAN__PLUGINS"
ckan config-tool $CKAN_INI "ckan.plugins = $CKAN__PLUGINS"

# Install local extension requirements early so CKAN CLI commands that load plugins
# (db init/upgrade, custom CLI, etc.) don't randomly fail on fresh volumes.
if [[ -f "/docker-entrypoint.d/00_install_local_extensions.sh" ]]
then
    echo "Installing local extension requirements (before prerun/db init)..."
    /bin/bash "/docker-entrypoint.d/00_install_local_extensions.sh"
fi

# Same generator step as start_ckan.sh; it must run before prerun.py.
echo "[metadata-profiles] Generating the dataset schema"
if ! METADATA_PROFILE_CONFIG=$(PYTHONUSERBASE="${APP_DIR}/.local" python3 -m ckanext.gdi_userportal.profile_packs.generator --output-dir "${APP_DIR}/generated")
then
    echo "[metadata-profiles] failed...not starting CKAN."
    exit 1
fi
if [[ -z "${METADATA_PROFILE_CONFIG//[[:space:]]/}" ]]
then
    echo "[metadata-profiles] the generator wrote no CKAN options...not starting CKAN."
    exit 1
fi
mapfile -t METADATA_PROFILE_OPTIONS <<< "$METADATA_PROFILE_CONFIG"
if ! ckan config-tool $CKAN_INI -s app:main "${METADATA_PROFILE_OPTIONS[@]}"
then
    echo "[metadata-profiles] could not write the CKAN options...not starting CKAN."
    exit 1
fi

# Same Solr sync as start_ckan.sh: a missing solr_schema module stops the start, any other failure
# is logged loudly and does not.
echo "[solr-schema] Syncing the Solr schema"
if ! PYTHONUSERBASE="${APP_DIR}/.local" python3 -c \
    'import importlib.util, sys; sys.exit(0 if importlib.util.find_spec("ckanext.gdi_userportal.profile_packs.solr_schema") else 1)'
then
    echo "[solr-schema] the installed ckanext-gdi-userportal has no solr_schema module...not starting CKAN."
    exit 1
fi
if ! PYTHONUSERBASE="${APP_DIR}/.local" python3 -m ckanext.gdi_userportal.profile_packs.solr_schema sync \
    --dataset-schema "${APP_DIR}/generated/dataset.yaml"
then
    echo "[solr-schema] WARNING: the Solr schema was not synced, see above. CKAN starts, but fields of the enabled profiles can be missing from the core. After a start that syncs it, run 'ckan search-index rebuild'."
fi

# Same Solr sync as start_ckan.sh; a failure never stops CKAN.
echo "[solr-schema] Syncing the Solr schema"
PYTHONUSERBASE="${APP_DIR}/.local" python3 -m ckanext.gdi_userportal.profile_packs.solr_schema sync \
    --dataset-schema "${APP_DIR}/generated/dataset.yaml" \
    || echo "[solr-schema] could not sync the Solr schema, see above"

# Run the prerun script to init CKAN and create the default admin user.
# It runs as root, so point it at the ckan user's site-packages, where the image installs the extensions.
PYTHONUSERBASE="${APP_DIR}/.local" python3 prerun.py

# Run any startup scripts provided by images extending this one
if [[ -d "/docker-entrypoint.d" ]]
then
    for f in /docker-entrypoint.d/*; do
        case "$f" in
            /docker-entrypoint.d/00_install_local_extensions.sh) echo "$0: Skipping $f (already ran earlier)";;
            *.sh)     echo "$0: Running init file $f"; . "$f" ;;
            *.py)     echo "$0: Running init file $f"; python3 "$f"; echo ;;
            *)        echo "$0: Ignoring $f (not an sh or py file)" ;;
        esac
        echo
    done
fi

CKAN_RUN="/usr/local/bin/ckan -c $CKAN_INI run -H 0.0.0.0"
CKAN_OPTIONS=""
if [ "$USE_DEBUGPY_FOR_DEV" = true ] ; then
    CKAN_RUN="/usr/local/bin/python -m debugpy --listen 0.0.0.0:5678 $CKAN_RUN"
    CKAN_OPTIONS="$CKAN_OPTIONS --disable-reloader"
fi

if [ "$USE_HTTPS_FOR_DEV" = true ] ; then
    CKAN_OPTIONS="$CKAN_OPTIONS -C unsafe.cert -K unsafe.key"
fi

supervisord --configuration /etc/supervisord.d/ckan.conf

# Start the development server as the ckan user with automatic reload
while true; do
    if command -v runuser >/dev/null 2>&1; then
        runuser -u ckan -- sh -lc "$CKAN_RUN $CKAN_OPTIONS"
    else
        su -s /bin/sh ckan -c "$CKAN_RUN $CKAN_OPTIONS"
    fi
    echo Exit with status $?. Restarting.
    sleep 2
done
