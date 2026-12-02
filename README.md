# Archival Tool

Bash utilities for creating and verifying compressed directory archives, with an optional verified transfer to another location.

## Scripts

- `archive_directory.sh` archives one directory. By default it keeps the original and creates a sibling `<directory>_archive` containing a `.tar.gz` archive, a metadata summary, checksums, and a log. With `--move`, it transfers the verified archive and removes the original only after destination verification.
- `archive_batch.sh` validates a tab-separated plan and runs the directory archiver for each entry. It performs a dry run unless `--execute` is supplied.

## Requirements

GNU/Linux with Bash, GNU tar, GNU coreutils and findutils, `flock`, `findmnt`, `rsync` (for transfers), and `ssh` (for remote transfers).

## Single directory

Create a local archive while retaining the source:

```bash
./archive_directory.sh /path/to/directory
```

Transfer the archive to a local destination directory and remove the source after verification:

```bash
./archive_directory.sh /path/to/directory --move /path/to/archive-destination
```

Use an SSH destination in `host:/absolute/path` form:

```bash
./archive_directory.sh /path/to/directory --move backup-host:/srv/archives
```

The script refuses to overwrite an existing archive or placeholder. It checks for special files and nested mount points, verifies the archive, and detects source changes during archiving. In `--move` mode it also verifies the transferred checksums and rechecks the source before removing it. Stop other processes from writing to the source during a move; the advisory lock only coordinates with cooperating jobs.

## Batch plan

Create a tab-separated file with `user`, absolute `source`, and optional `destination` columns. An empty destination means local-only archival. Lines beginning with `#` are ignored.

```tsv
user	source	destination
alice	/home/alice/project	
bob	/home/bob/data	backup-host:/srv/archives
```

Validate and preview the plan:

```bash
./archive_batch.sh plan.tsv
```

Run the validated jobs:

```bash
./archive_batch.sh plan.tsv --execute
```

The batch script writes a timestamped TSV report and log in its current directory. Review the plan before execution, especially when using `--move`, which removes source directories after successful verification.

## Restore

Inspect the archive contents, then extract into an empty directory:

```bash
tar -tzf project.tar.gz
mkdir restored-project
tar -xzf project.tar.gz -C restored-project
```

Archives preserve ACLs, extended attributes, numeric ownership, and sparse files. Restoring ownership and metadata may require appropriate privileges and compatible tools.
