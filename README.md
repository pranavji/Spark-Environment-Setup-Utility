# Spark Environment Setup Utility

Automated setup scripts for a full Apache Spark development environment on **Ubuntu 22.04 LTS**. Installs and configures Hadoop, Spark, Hive, MariaDB, and IntelliJ IDEA in a single command, with built-in version management to keep download URLs valid over time.

---

## What Gets Installed

| Component | Default Version | Install Path |
|---|---|---|
| OpenJDK | 17 (via apt) | `/usr/lib/jvm/java-17-openjdk-amd64` |
| Apache Hadoop | 3.3.6 | `/opt/hadoop` |
| Apache Spark | 3.5.1 | `/opt/spark` |
| Apache Hive | 3.1.3 | `/opt/hive` |
| MariaDB | latest (via apt) | system service |
| IntelliJ IDEA Community | 2024.1.4 | `/opt/idea-IC-*` |
| PySpark | matches Spark version | via pip3 |
| Python 3 + Jupyter | latest (via apt/pip) | system |

All versions are controlled by [`versions.properties`](versions.properties) and can be updated automatically.

---

## Repository Structure

```
Spark-Environment-Setup-Utility/
├── spark-pilot.sh          # Entry point — run this script
├── setup-spark-env.sh      # Full environment installer (10 phases)
├── check-versions.sh       # Version validator and updater
├── versions.properties     # Component version config (source of truth)
└── version-check-report.txt  # Generated after each version check
```

---

## Prerequisites

- Ubuntu 22.04 LTS
- `curl` installed (`apt-get install -y curl`)
- Internet access to Apache mirrors and JetBrains CDN
- Root / sudo access (required for installation phases)

---

## Quick Start

```bash
# Clone or download the repository
cd Spark-Environment-Setup-Utility

# Option A — install with the versions pinned in versions.properties
sudo bash spark-pilot.sh --terraform

# Option B — check for latest versions first, then install
sudo bash spark-pilot.sh --all
```

---

## spark-pilot.sh — Entry Point

`spark-pilot.sh` is the single entry point that orchestrates all operations. Running it with no arguments prints help.

```
bash spark-pilot.sh <mode>
```

### Modes

| Flag | Alias | Root? | What it does |
|---|---|---|---|
| `-u` | `--update-versions` | No | Check download URLs + discover latest releases, write results to `versions.properties` |
| `-t` | `--terraform` | **Yes** | Run the full environment installer using current `versions.properties` |
| `-a` | `--all` | **Yes** | Run version update first, then immediately run the installer |
| `-h` | `--help` | No | Print help |

### Examples

```bash
# Check and update versions only — safe to run without root
bash spark-pilot.sh -u

# Install using pinned versions (no version check)
sudo bash spark-pilot.sh -t

# Update to latest verified versions, then install — recommended for first-time setup
sudo bash spark-pilot.sh -a

# Print help
bash spark-pilot.sh --help
```

### Combined mode (`--all`) flow

```
spark-pilot.sh --all
  ├── Step 1: check-versions.sh --update
  │     ├── Probe each download URL (HEAD request)
  │     ├── Scrape Apache mirrors for latest release
  │     ├── Query JetBrains API for latest IntelliJ
  │     ├── Write version-check-report.txt
  │     └── Update versions.properties + stamp LAST_VERIFIED
  └── Step 2: setup-spark-env.sh
        └── Read versions.properties → run 10 install phases
```

---

## Version Management

### versions.properties

The canonical version config file. All scripts read from this file — nothing is hardcoded elsewhere.

```properties
HADOOP_VERSION=3.3.6
SPARK_VERSION=3.5.1
HIVE_VERSION=3.1.3
INTELLIJ_VERSION=2024.1.4

# Stamped automatically by check-versions.sh --update
LAST_VERIFIED=2026-03-27T08:00:00
```

Edit this file manually to pin specific versions, or let `check-versions.sh` manage it automatically.

### check-versions.sh

Validates availability and discovers newer releases without performing any installation.

```bash
# Report only — reads versions.properties, checks URLs, prints results
bash check-versions.sh

# Also write latest found versions back to versions.properties
bash check-versions.sh --update
```

**What it checks:**

| Component | Source |
|---|---|
| Hadoop | Apache downloads index (`downloads.apache.org/hadoop/common/`) |
| Spark | Apache downloads index (`downloads.apache.org/spark/`) |
| Hive | Apache downloads index (`downloads.apache.org/hive/`) |
| IntelliJ | JetBrains data API (`data.services.jetbrains.com`) |

**Output:**
- Color-coded terminal report showing current version, URL status (OK / UNAVAILABLE), and latest available
- `version-check-report.txt` — plain-text version of the same report (suitable for email or CI logs)
- Non-zero exit code if any download URL is unreachable (allows cron/CI to detect failures)

**Sample terminal output:**
```
========================================================
 Spark Environment — Version Availability Check
 2026-03-27 08:00:00 UTC
========================================================

  Hadoop       current=3.3.6        available   latest=3.3.6        (up to date)
  Spark        current=3.5.1        available   latest=3.5.3        (update available)
  Hive         current=3.1.3        available   latest=3.1.3        (up to date)
  IntelliJ     current=2024.1.4     available   latest=2024.3.1     (update available)

--------------------------------------------------------
 SUMMARY
--------------------------------------------------------
  [OK]   Hadoop 3.3.6: OK
  [WARN] Spark: newer version available (3.5.1 → 3.5.3)
  [OK]   Hive 3.1.3: OK
  [WARN] IntelliJ: newer version available (2024.1.4 → 2024.3.1)
```

### Periodic version checking (cron)

Run the check weekly so broken download URLs are caught before you need them:

```bash
# Edit crontab
crontab -e

# Add — runs every Monday at 08:00, appends to log
0 8 * * 1  /path/to/Spark-Environment-Setup-Utility/check-versions.sh >> /var/log/spark-version-check.log 2>&1
```

The non-zero exit on failure can trigger alerts in any monitoring system that watches cron job exit codes.

---

## setup-spark-env.sh — Installer Phases

The installer runs 10 sequential phases. Each phase is idempotent where possible (checks before downloading/extracting).

| Phase | Description |
|---|---|
| 1 — Prerequisites | `apt-get update/upgrade`, installs OpenJDK 17, Python 3, Scala, Maven, build tools, PySpark via pip |
| 2 — SSH | Enables SSH daemon, generates RSA key pair if absent, adds to `authorized_keys` (required for Hadoop pseudo-distributed mode) |
| 3 — Hadoop | Downloads tarball, extracts to `/opt`, symlinks to `/opt/hadoop`, writes `core-site.xml`, `hdfs-site.xml`, `mapred-site.xml`, `yarn-site.xml`, formats NameNode |
| 4 — Spark | Downloads tarball, extracts to `/opt`, symlinks to `/opt/spark`, writes `spark-env.sh` and `spark-defaults.conf` |
| 5 — Hive | Downloads tarball, extracts to `/opt`, symlinks to `/opt/hive`, fixes Guava JAR conflict with Hadoop, writes `hive-site.xml` (Derby metastore), initialises schema |
| 6 — MariaDB | Installs via apt, secures root account, creates `sparkdb` database and `sparkuser`, seeds `department` and `employee` tables with sample data, installs MySQL Workbench |
| 7 — IntelliJ IDEA | Downloads Community edition tarball, extracts to `/opt`, creates `.desktop` launcher |
| 8 — Environment variables | Writes `/etc/profile.d/spark-dev.sh` with all `JAVA_HOME`, `HADOOP_HOME`, `SPARK_HOME`, `HIVE_HOME`, `PATH` exports; sources into all user `.bashrc` files |
| 9 — Project templates | Creates `/opt/spark-templates/` with a PySpark word count script and a Java Maven project (pom.xml + WordCount.java) |
| 10 — Verification | Prints installed versions of all components, runs a PySpark smoke test, queries the MariaDB sample table |

### Install log

All output is mirrored to `/var/log/spark-env-setup.log`.

---

## Post-Install

### Activate environment variables

```bash
source /etc/profile.d/spark-dev.sh
# or simply open a new terminal — it sources automatically via .bashrc
```

### MariaDB credentials

| Setting | Value |
|---|---|
| Root password | `rootpass` |
| User | `sparkuser` |
| Password | `sparkpass` |
| Database | `sparkdb` |

```bash
mysql -u sparkuser -psparkpass sparkdb
```

### Sample data

Two tables are seeded in `sparkdb`:

- `department` — Engineering (Bangalore), Data Science (Hyderabad), DevOps (Pune)
- `employee` — 5 rows with name, department, salary, hire date

### Project templates

```
/opt/spark-templates/
├── pyspark/
│   └── word_count.py          # PySpark word count (local mode)
└── java-spark/
    ├── pom.xml                 # Maven project, Spark + Lombok deps
    └── src/main/java/com/example/
        └── WordCount.java      # Java Spark word count
```

Run the PySpark template:
```bash
spark-submit /opt/spark-templates/pyspark/word_count.py
```

### IntelliJ IDEA

```bash
# Launch from terminal
/opt/idea-IC-*/bin/idea.sh

# Or use the desktop launcher added to Applications > Development > IDE
```

Recommended plugins to install on first launch: **Lombok**, **CSV Editor**, **GitHub Copilot**.

---

## Hadoop Pseudo-Distributed Mode

The setup configures Hadoop in pseudo-distributed (single-node) mode with HDFS on `localhost:9000`.

```bash
# Start HDFS
$HADOOP_HOME/sbin/start-dfs.sh

# Start YARN
$HADOOP_HOME/sbin/start-yarn.sh

# Check running daemons
jps
# Expected: NameNode, DataNode, SecondaryNameNode, ResourceManager, NodeManager

# Web UIs
# HDFS NameNode:  http://localhost:9870
# YARN:           http://localhost:8088
```

---

## Troubleshooting

**`setup-spark-env.sh` fails to download a component**
Run `bash spark-pilot.sh -u` to check if the configured version URL is still reachable. If it shows UNAVAILABLE, run `bash spark-pilot.sh -a` to update to the latest available version and retry.

**`versions.properties` not found**
Ensure you run `spark-pilot.sh` from inside the repository directory, or use an absolute path: `sudo bash /path/to/spark-pilot.sh -t`.

**Hive metastore errors on second run**
The Derby metastore at `/tmp/metastore_db` persists between runs. If the schema is already initialised, `schematool` will emit a warning — this is expected and harmless.

**PySpark smoke test fails**
Confirm `JAVA_HOME` is set correctly:
```bash
source /etc/profile.d/spark-dev.sh
echo $JAVA_HOME
java -version
```

**MySQL Workbench not installed**
The installer tries `apt-get` then `snap`. If both fail, install manually:
```bash
sudo snap install mysql-workbench-community
```
