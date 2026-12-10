<!--
SPDX-FileCopyrightText: 2006-2024 Open Knowledge Foundation and contributors

SPDX-License-Identifier: AGPL-3.0-only
-->

Use scripts in this folder to run extra initialization steps in your custom CKAN images.
Any file with `.sh` or `.py` extension will be executed just after the main initialization
script (`prerun.py`) is executed and just before the web server and supervisor processes are
started.

A `.sh` file is sourced into the start script, so it can use `config_set` (from `ckan/setup/start_ckan_common.sh`)
to write CKAN ini options: `config_set -s app:main "key = value"`. A failed `config_set` stops the start, so use it
for every option whose default is less safe than the one you set (the `ckan.auth.*` rules, for example). A script
that fails otherwise only logs `[entrypoint] WARNING: <file> exited with status N` and the start goes on.
