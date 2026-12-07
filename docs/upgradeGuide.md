# Upgrade guide

This guide moves an existing Pnyx deployment from one version to the next
without losing member data, for the operator who runs the server.

Names are placeholders: `<the-container>` for the application container,
`<the-database>` for its database, served by `<the-database-container>` and
`<the-database-role>`, `<the-settings-file>` for the environment file,
`<the-backup-directory>` for the dump, `<the-archive>` for the image archive,
and `<the-previous-image>` and `<the-new-image>` for the two image tags.

## 1. Which path applies

In the alpha the instance carries only test data, and an upgrade may reset the
database: stop the container, destroy the database, create an empty one, run
the database changes, seed the sign-in provider and start the new version.
Nothing is dumped or restored, because test data has no migration path. The
settings file is still copied first.

A reset from an empty database applies only in the alpha. From the beta onward
every upgrade is in place. One backup is taken before each upgrade so that the
previous version can be restored if the upgrade fails.

There is no scheduled backup system in Pnyx. Backups outside upgrades are
handled manually by the organization's IT administrator.

## 2. Before the upgrade

Record four things before anything is stopped.

1. The image tag: `docker inspect --format '{{.Config.Image}}'
   <the-container>`.
2. The revision in the running container: `docker exec <the-container> cat
   /app-revision.txt`. Tag and revision must agree. If they do not, stop.
3. A copy of the settings file, owner only: `install -d -m 700
   <the-backup-directory>`, then `install -m 600 <the-settings-file>
   <the-backup-directory>/settings-<revision>-<date>`. The file holds the
   database password and the secret key base.
4. The container definition: `docker inspect <the-container> >
   <the-backup-directory>/container-<revision>.json`, `chmod 600` on the file,
   and the exact `docker run` command in the operations log.

## 3. The backup

Run the dump from the database container while the application still serves.

```sh
umask 077
install -d -m 700 <the-backup-directory>
F=<the-backup-directory>/<the-database>-$(docker exec <the-container> cat /app-revision.txt)-$(date -u +%Y%m%dT%H%M%SZ).dump
docker exec <the-database-container> pg_dump -U <the-database-role> -d <the-database> -Fc > "$F"
sha256sum "$F" > "$F.sha256" && sha256sum -c "$F.sha256"
docker exec -i <the-database-container> pg_restore --list < "$F" > "$F.list"
```

The list must name the tables, the member, question and vote tables among
them. A file that fails the checksum, or whose list does not name the tables,
is not a backup, and the upgrade does not start.

Record the path, the checksum and the counts of members, questions and votes.

## 4. The upgrade in order

Check the archive and load the image.

```sh
sha256sum <the-archive> && docker load -i <the-archive>
docker run --rm --entrypoint cat <the-new-image> /app-revision.txt
```

The checksum must equal the one the build host published, and the revision
inside the image must equal the tag and the approved commit. A tag and a
revision that disagree mean the wrong image, and the upgrade stops.

Run the database changes from the new image, before it serves.

```sh
docker run --rm --network <the-network> --env-file <the-settings-file> \
  --entrypoint bin/migrate <the-new-image>
```

Expect exit status 0 and one line per migration, the last naming the highest.
The migration folder at this revision holds 112 files and 111 migrations; the
extra file, `.formatter.exs`, is a formatter setting and not a migration. A
failed migration leaves the database partly migrated, and section 6 applies.

Seed the sign-in provider.

```sh
docker run --rm --network <the-network> --env-file <the-settings-file> \
  --entrypoint bin/pnyx <the-new-image> eval 'Pnyx.Release.seed_sign_in()'
```

Before the first start of the new version on an upgraded database, the sign-in
provider must be seeded with `bin/pnyx eval 'Pnyx.Release.seed_sign_in()'`,
because a database filled by an earlier version may hold no provider row and
the new version then refuses to start. The command prints one line per
provider and is safe to run again.

Put the new container in place, keeping the old one.

```sh
docker stop <the-container> && docker rename <the-container> <the-previous-container>
docker run -d --name <the-container> --network <the-network> \
  --env-file <the-settings-file> --restart unless-stopped <the-new-image>
```

Add any setting the new version now requires at boot, or the server refuses to
start. The rename keeps the old container stopped and untouched, and the
previous image is not removed. Keep both until the upgrade is verified, and
record the result, the time and the revision in the operations log.

## 5. The checks after the start

Run every check. One failure is a failure of the upgrade.

- Container up: `docker inspect --format '{{.State.Status}} {{.RestartCount}}'
  <the-container>` answers `running 0` two minutes after the start, and the
  log contains no raise.
- Revision: `docker exec <the-container> cat /app-revision.txt` prints the
  version installed, equal to `<the-new-image>` and to the approved commit.
- Sign-in page: a request returns 200 and offers the configured provider.
- Public pages: each public information page returns 200, and each page that
  requires a member redirects to the sign-in page.

The founding operator line is not expected again on an upgraded database. That
line is written once at the first production start, and the table behind it is
never rewritten. Its absence is normal and is not a pass condition.

## 6. If the upgrade fails

A failed migration, a container that exits or restarts, a raise in the boot
log, a wrong or short schema version, a failed check from section 5, or a
member error traced to the upgrade all count as a failure.

Do not fix forward. Once a failure is declared, no further change goes into
the new container and no further migration runs. The operator restores; the
developer fixes the cause for the next release. Two failures are exceptions,
because the database is untouched: a wrong setting named by the boot error,
corrected and the container recreated on the same image, and a wrong image or
unstamped revision, replaced. Everything else is a restore, in this order.

0. Verify the dump: `sha256sum -c "$F.sha256"`.
1. Stop the new container and rename it so the name is free.
2. End every connection to the database:

   ```sql
   SELECT pg_terminate_backend(pid) FROM pg_stat_activity
     WHERE datname = '<the-database>' AND pid <> pg_backend_pid();
   ```

3. Drop the database, recreate it empty and owned by the application role,
   create the extensions before loading, and grant the application role on the
   public schema.
4. Load the dump with `pg_restore --no-owner --exit-on-error` from the
   database container, reading the host file.
5. Read the schema version and the member count before any application touches
   the data. If either differs from the recorded value, do not start: restore
   again from a second copy, and if that fails the instance stays down and the
   owner is told.
6. Start the previous image under the name the container had before, with the
   saved settings copy, so that the address, network and port return as they
   were, then run the checks of section 5 again. A restore is finished only
   when the previous version passes them.

A restore cannot give back anything written between the start of the dump and
the stop of the new container: in the normal case the verification time, a few
minutes. Members, questions, votes and delegations written then are lost,
sequences return to their dump values, and identifiers from the window are
used again. The dump also does not undo a settings change; the saved copy of
the file does.

## 7. What a restore can and cannot undo

An added column, a new table or a new index is undone by the dump alone: the
schema returns to the previous shape and the rows written into the new
structures are gone.

A change that rewrote or removed data is undone by the dump, and only by the
dump. Reverting the image leaves the old code reading rewritten data.

A removed setting, or one that changed its name, is not undone by the dump,
and neither is a renamed package, a wrong tag or a damaged archive. The saved
settings copy and the previous image bring the old behaviour back, and both
must be checked before the instance is relied on.

## 8. Not yet verified

One rehearsal has been run, on the build host, on a throwaway database and two
real images, with invented settings. It covered the backup, the database
changes from the new image, the seed of the sign-in provider, the start of the
new version, the checks of section 5, and a restore that returned the previous
version with its data and its schema version. Everything else in this guide
was not run.

In particular, three things have not been exercised: where the backup is
stored on the server and the permissions on that directory, a database change
that fails part way, and a container that stops after it has served. No
command here has been run against a production server.
