<!--
SPDX-FileCopyrightText: 2026 Stichting Health-RI

SPDX-License-Identifier: CC-BY-4.0
-->
# Running more than one replica

The image can run as one container or as several replicas of the same deployment (for example in
Kubernetes) that share one database, one Solr core and one Redis. This page lists what each replica
does at start and what keeps them from getting in each other's way. A single replica needs none of it
and behaves as before.

## What every replica does at start

| Step | With several replicas | Where |
|---|---|---|
| Generate the dataset schema | Every replica generates it from its own environment. **Give all replicas the same `GDI_METADATA_PROFILES`, `GDI_METADATA_MAIN_PROFILE`, `GDI_METADATA_FORM_LANGUAGES` and `CKAN__PLUGINS`**: replicas with different values would show and index datasets differently. | `start_ckan_common.sh` |
| Sync the Solr core | Replicas that start together converge: the sync sends its changes in one request, plans again when Solr refuses it because another replica got in first, and the core is reloaded once. The sync only adds fields, so replicas with different profile sets do not delete each other's fields. | `solr_schema sync` of `ckanext-gdi-userportal` |
| Set up the database (`db init`, the migrations, the sysadmin) | One replica at a time, under a Postgres advisory lock. The others wait, find the work done and go on. A replica that waits longer than `PRERUN_LOCK_TIMEOUT` seconds (600 by default) stops its start. The lock is released when the replica's process ends, also when it dies. | `ckan/setup/prerun.py` |
| Cron jobs: `harvester run` every 15 minutes, `clean-harvest-log` every Sunday | One replica per interval runs the job: it sets a Redis key (`gdi:cron-lock:<job>`) that expires after 10 minutes (the log clean: 1 hour) and the others skip the job and say so in the log. A Redis that cannot be reached stops the job. | `ckan/setup/cron_lock.py`, `ckan/config/crontab` |

## What you run once, not per replica

- The Solr sequence for a refused change (`sync --allow-replace`, clear, reload, rebuild) and the
  `search-index rebuild` after it: see *Updating an existing deployment* in
  [metadata-profiles.md](metadata-profiles.md). Run them from one container or a one-off container. A
  replica whose start stops with `[solr-schema] ERROR` (exit 3) does not come up until the sequence has been run.
- `solr_schema sync --remove-leftovers`, if you use it (see *Remove a profile*). A deployment that shares its
  core with another one must not run it at all.
- `harvester job <source id>` for a manual harvest.

## What is not covered

- A rolling update in which replicas of two image versions run side by side and one of them has already
  changed the database or the Solr core. Do the steps of *Updating an existing deployment* with the old
  replicas stopped when the new version needs a migration.
- The cron lock holds for its time to live, not for the length of the job. A `harvester run` that takes longer
  than the 15 minutes between two ticks can overlap with the next one, as it can with a single replica.
