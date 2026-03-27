#!/bin/bash
# =============================================================
# setup-spark-env.sh
# Spark Development Environment Setup — Ubuntu 22.04 LTS
# Versions are read from versions.properties (managed by
# check-versions.sh — run that script to validate and update).
# Usage: sudo bash setup-spark-env.sh
# =============================================================
set -euo pipefail

# ── Load versions from properties file ────────────────────────
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
VERSIONS_FILE="$SCRIPT_DIR/versions.properties"

if [[ ! -f "$VERSIONS_FILE" ]]; then
  echo "ERROR: $VERSIONS_FILE not found. Cannot determine component versions." >&2
  exit 1
fi

# Strip comment lines and blank lines, then source the rest.
# shellcheck source=versions.properties
source <(grep -v '^\s*#' "$VERSIONS_FILE" | grep -v '^\s*$')

# ── Configuration ─────────────────────────────────────────────
INSTALL_DIR="/opt"
LOG_FILE="/var/log/spark-env-setup.log"

HADOOP_HOME="$INSTALL_DIR/hadoop"
SPARK_HOME="$INSTALL_DIR/spark"
HIVE_HOME="$INSTALL_DIR/hive"

MARIADB_ROOT_PASS="rootpass"
MARIADB_USER="sparkuser"
MARIADB_PASS="sparkpass"
MARIADB_DB="sparkdb"

# ── Colours ────────────────────────────────────────────────────
RED='\033[0;31m'; GREEN='\033[0;32m'; YELLOW='\033[1;33m'; CYAN='\033[0;36m'; NC='\033[0m'

log()   { echo -e "${GREEN}[$(date '+%H:%M:%S')] $*${NC}"    | tee -a "$LOG_FILE"; }
info()  { echo -e "${CYAN}  → $*${NC}"                       | tee -a "$LOG_FILE"; }
warn()  { echo -e "${YELLOW}[WARN] $*${NC}"                  | tee -a "$LOG_FILE"; }
error() { echo -e "${RED}[ERROR] $*${NC}"                    | tee -a "$LOG_FILE"; exit 1; }

[[ $EUID -ne 0 ]] && error "Run as root or with sudo."

mkdir -p "$(dirname "$LOG_FILE")"
log "Logging to $LOG_FILE"

# ── Helper: get JAVA_HOME ──────────────────────────────────────
get_java_home() {
  dirname "$(dirname "$(readlink -f "$(which java)")")"
}

# =============================================================
# Phase 1: System Prerequisites
# =============================================================
phase1_prerequisites() {
  log "=== Phase 1: System Prerequisites ==="

  apt-get update -y && apt-get upgrade -y

  apt-get install -y \
    build-essential wget curl git unzip zip \
    gnupg2 software-properties-common apt-transport-https ca-certificates \
    openssh-server openssh-client net-tools \
    openjdk-17-jdk \
    python3 python3-pip python3-venv python3-dev \
    scala maven

  # Set JDK 17 as default
  update-alternatives --set java /usr/lib/jvm/java-17-openjdk-amd64/bin/java 2>/dev/null || \
    update-alternatives --install /usr/bin/java java "$(readlink -f "$(which java)")" 1

  pip3 install --quiet "pyspark==${SPARK_VERSION}" findspark jupyter

  log "Phase 1 complete — $(java -version 2>&1 | head -1)"
}

# =============================================================
# Phase 2: SSH Setup (required for Hadoop pseudo-distributed)
# =============================================================
phase2_ssh() {
  log "=== Phase 2: SSH Setup ==="

  systemctl enable ssh && systemctl start ssh

  if [[ ! -f ~/.ssh/id_rsa ]]; then
    ssh-keygen -t rsa -P "" -f ~/.ssh/id_rsa -q
    info "Generated new RSA key pair"
  fi

  cat ~/.ssh/id_rsa.pub >> ~/.ssh/authorized_keys
  chmod 600 ~/.ssh/authorized_keys

  ssh-keyscan -H localhost >> ~/.ssh/known_hosts 2>/dev/null
  ssh-keyscan -H 0.0.0.0   >> ~/.ssh/known_hosts 2>/dev/null

  log "Phase 2 complete"
}

# =============================================================
# Phase 3: Hadoop
# =============================================================
phase3_hadoop() {
  log "=== Phase 3: Hadoop $HADOOP_VERSION ==="

  local TAR="hadoop-${HADOOP_VERSION}.tar.gz"
  local URL="https://downloads.apache.org/hadoop/common/hadoop-${HADOOP_VERSION}/${TAR}"
  local EXTRACTED="$INSTALL_DIR/hadoop-${HADOOP_VERSION}"

  if [[ ! -d "$EXTRACTED" ]]; then
    info "Downloading Hadoop…"
    wget -q "$URL" -O "/tmp/$TAR" || error "Failed to download Hadoop from $URL"
    tar -xzf "/tmp/$TAR" -C "$INSTALL_DIR"
    rm -f "/tmp/$TAR"
  fi

  ln -sfn "$EXTRACTED" "$HADOOP_HOME"

  local JAVA_HOME_PATH
  JAVA_HOME_PATH="$(get_java_home)"

  # hadoop-env.sh
  grep -q "^export JAVA_HOME" "$HADOOP_HOME/etc/hadoop/hadoop-env.sh" 2>/dev/null || \
    echo "export JAVA_HOME=${JAVA_HOME_PATH}" >> "$HADOOP_HOME/etc/hadoop/hadoop-env.sh"

  # core-site.xml
  cat > "$HADOOP_HOME/etc/hadoop/core-site.xml" <<'XML'
<?xml version="1.0" encoding="UTF-8"?>
<?xml-stylesheet type="text/xsl" href="configuration.xsl"?>
<configuration>
  <property>
    <name>fs.defaultFS</name>
    <value>hdfs://localhost:9000</value>
  </property>
</configuration>
XML

  # hdfs-site.xml
  cat > "$HADOOP_HOME/etc/hadoop/hdfs-site.xml" <<'XML'
<?xml version="1.0" encoding="UTF-8"?>
<?xml-stylesheet type="text/xsl" href="configuration.xsl"?>
<configuration>
  <property><name>dfs.replication</name><value>1</value></property>
  <property><name>dfs.namenode.name.dir</name><value>/tmp/hadoop/namenode</value></property>
  <property><name>dfs.datanode.data.dir</name><value>/tmp/hadoop/datanode</value></property>
</configuration>
XML

  # mapred-site.xml
  cat > "$HADOOP_HOME/etc/hadoop/mapred-site.xml" <<'XML'
<?xml version="1.0" encoding="UTF-8"?>
<?xml-stylesheet type="text/xsl" href="configuration.xsl"?>
<configuration>
  <property><name>mapreduce.framework.name</name><value>yarn</value></property>
</configuration>
XML

  # yarn-site.xml
  cat > "$HADOOP_HOME/etc/hadoop/yarn-site.xml" <<'XML'
<?xml version="1.0" encoding="UTF-8"?>
<?xml-stylesheet type="text/xsl" href="configuration.xsl"?>
<configuration>
  <property>
    <name>yarn.nodemanager.aux-services</name>
    <value>mapreduce_shuffle</value>
  </property>
</configuration>
XML

  # Format NameNode
  mkdir -p /tmp/hadoop/namenode /tmp/hadoop/datanode
  "$HADOOP_HOME/bin/hdfs" namenode -format -force 2>&1 | grep -E "Storage|Formatting|ERROR" || true

  log "Phase 3 complete — Hadoop $HADOOP_VERSION"
}

# =============================================================
# Phase 4: Spark
# =============================================================
phase4_spark() {
  log "=== Phase 4: Spark $SPARK_VERSION ==="

  local TAR="spark-${SPARK_VERSION}-bin-hadoop3.tgz"
  local URL="https://downloads.apache.org/spark/spark-${SPARK_VERSION}/${TAR}"
  local EXTRACTED="$INSTALL_DIR/spark-${SPARK_VERSION}-bin-hadoop3"

  if [[ ! -d "$EXTRACTED" ]]; then
    info "Downloading Spark…"
    wget -q "$URL" -O "/tmp/$TAR" || error "Failed to download Spark from $URL"
    tar -xzf "/tmp/$TAR" -C "$INSTALL_DIR"
    rm -f "/tmp/$TAR"
  fi

  ln -sfn "$EXTRACTED" "$SPARK_HOME"

  local JAVA_HOME_PATH
  JAVA_HOME_PATH="$(get_java_home)"

  # spark-env.sh
  cp "$SPARK_HOME/conf/spark-env.sh.template" "$SPARK_HOME/conf/spark-env.sh"
  cat >> "$SPARK_HOME/conf/spark-env.sh" <<EOF
export JAVA_HOME=${JAVA_HOME_PATH}
export HADOOP_HOME=${HADOOP_HOME}
export HADOOP_CONF_DIR=${HADOOP_HOME}/etc/hadoop
export SPARK_HOME=${SPARK_HOME}
export PYSPARK_PYTHON=python3
EOF

  # spark-defaults.conf
  cp "$SPARK_HOME/conf/spark-defaults.conf.template" "$SPARK_HOME/conf/spark-defaults.conf"
  cat >> "$SPARK_HOME/conf/spark-defaults.conf" <<'CONF'
spark.master                     local[*]
spark.driver.memory              2g
spark.executor.memory            2g
CONF

  log "Phase 4 complete — Spark $SPARK_VERSION"
}

# =============================================================
# Phase 5: Hive
# =============================================================
phase5_hive() {
  log "=== Phase 5: Hive $HIVE_VERSION ==="

  local TAR="apache-hive-${HIVE_VERSION}-bin.tar.gz"
  local URL="https://downloads.apache.org/hive/hive-${HIVE_VERSION}/${TAR}"
  local EXTRACTED="$INSTALL_DIR/apache-hive-${HIVE_VERSION}-bin"

  if [[ ! -d "$EXTRACTED" ]]; then
    info "Downloading Hive…"
    wget -q "$URL" -O "/tmp/$TAR" || error "Failed to download Hive from $URL"
    tar -xzf "/tmp/$TAR" -C "$INSTALL_DIR"
    rm -f "/tmp/$TAR"
  fi

  ln -sfn "$EXTRACTED" "$HIVE_HOME"

  # Fix Guava conflict: Hive 3.1.x ships guava-19 but Hadoop 3.3.x needs guava-27+
  local HIVE_GUAVA
  HIVE_GUAVA=$(find "$HIVE_HOME/lib" -name "guava-*.jar" 2>/dev/null | head -1)
  local HADOOP_GUAVA
  HADOOP_GUAVA=$(find "$HADOOP_HOME/share/hadoop/common/lib" -name "guava-*.jar" 2>/dev/null | head -1)
  if [[ -n "$HIVE_GUAVA" && -n "$HADOOP_GUAVA" ]]; then
    rm -f "$HIVE_GUAVA"
    cp "$HADOOP_GUAVA" "$HIVE_HOME/lib/"
    info "Guava jar replaced: $(basename "$HADOOP_GUAVA")"
  fi

  # hive-site.xml (Derby embedded metastore)
  mkdir -p "$HIVE_HOME/conf"
  cat > "$HIVE_HOME/conf/hive-site.xml" <<'XML'
<?xml version="1.0" encoding="UTF-8" standalone="no"?>
<?xml-stylesheet type="text/xsl" href="configuration.xsl"?>
<configuration>
  <property>
    <name>javax.jdo.option.ConnectionURL</name>
    <value>jdbc:derby:;databaseName=/tmp/metastore_db;create=true</value>
  </property>
  <property>
    <name>javax.jdo.option.ConnectionDriverName</name>
    <value>org.apache.derby.jdbc.EmbeddedDriver</value>
  </property>
  <property>
    <name>hive.metastore.warehouse.dir</name>
    <value>/user/hive/warehouse</value>
  </property>
  <property>
    <name>hive.exec.scratchdir</name>
    <value>/tmp/hive</value>
  </property>
  <property>
    <name>hive.cli.print.header</name>
    <value>true</value>
  </property>
  <property>
    <name>hive.metastore.schema.verification</name>
    <value>false</value>
  </property>
</configuration>
XML

  mkdir -p /tmp/hive

  # Initialize metastore schema
  "$HIVE_HOME/bin/schematool" -dbType derby -initSchema 2>&1 | tail -3 || \
    warn "Hive schematool: schema may already exist"

  log "Phase 5 complete — Hive $HIVE_VERSION"
}

# =============================================================
# Phase 6: MariaDB
# =============================================================
phase6_mariadb() {
  log "=== Phase 6: MariaDB ==="

  apt-get install -y mariadb-server mariadb-client
  systemctl enable mariadb && systemctl start mariadb

  # Bootstrap DB, user, and sample data
  mysql -u root <<SQL
ALTER USER 'root'@'localhost' IDENTIFIED BY '${MARIADB_ROOT_PASS}';
DELETE FROM mysql.user WHERE User='';
DROP DATABASE IF EXISTS test;
DELETE FROM mysql.db WHERE Db='test' OR Db='test\\_%';

CREATE DATABASE IF NOT EXISTS ${MARIADB_DB}
  CHARACTER SET utf8mb4 COLLATE utf8mb4_unicode_ci;

CREATE USER IF NOT EXISTS '${MARIADB_USER}'@'localhost'
  IDENTIFIED BY '${MARIADB_PASS}';
GRANT ALL PRIVILEGES ON ${MARIADB_DB}.* TO '${MARIADB_USER}'@'localhost';
FLUSH PRIVILEGES;

USE ${MARIADB_DB};

CREATE TABLE IF NOT EXISTS department (
  dept_id   INT PRIMARY KEY AUTO_INCREMENT,
  dept_name VARCHAR(100) NOT NULL,
  location  VARCHAR(100)
);

CREATE TABLE IF NOT EXISTS employee (
  emp_id    INT PRIMARY KEY AUTO_INCREMENT,
  name      VARCHAR(100) NOT NULL,
  dept_id   INT,
  salary    DECIMAL(10,2),
  hire_date DATE,
  FOREIGN KEY (dept_id) REFERENCES department(dept_id)
);

INSERT INTO department (dept_name, location) VALUES
  ('Engineering', 'Bangalore'),
  ('Data Science', 'Hyderabad'),
  ('DevOps',       'Pune')
ON DUPLICATE KEY UPDATE dept_name = dept_name;

INSERT INTO employee (name, dept_id, salary, hire_date) VALUES
  ('Alice Kumar',   1, 95000.00, '2021-03-15'),
  ('Bob Sharma',    2, 88000.00, '2020-07-01'),
  ('Carol Patel',   1, 102000.00,'2019-11-20'),
  ('David Nair',    3, 79000.00, '2022-01-10'),
  ('Eva Reddy',     2, 91000.00, '2021-09-05')
ON DUPLICATE KEY UPDATE name = name;
SQL

  # MySQL Workbench
  apt-get install -y mysql-workbench 2>/dev/null || \
    snap install mysql-workbench-community 2>/dev/null || \
    warn "MySQL Workbench not installed — install manually via snap or deb."

  log "Phase 6 complete — MariaDB: ${MARIADB_USER}/${MARIADB_PASS}@${MARIADB_DB}"
}

# =============================================================
# Phase 7: IntelliJ IDEA Community Edition
# =============================================================
phase7_intellij() {
  log "=== Phase 7: IntelliJ IDEA Community $INTELLIJ_VERSION ==="

  local TAR="ideaIC-${INTELLIJ_VERSION}.tar.gz"
  local URL="https://download.jetbrains.com/idea/${TAR}"

  if ! ls "$INSTALL_DIR"/idea-IC-* &>/dev/null; then
    info "Downloading IntelliJ IDEA…"
    wget -q "$URL" -O "/tmp/$TAR" || error "Failed to download IntelliJ from $URL"
    tar -xzf "/tmp/$TAR" -C "$INSTALL_DIR"
    rm -f "/tmp/$TAR"
  fi

  local IDEA_DIR
  IDEA_DIR=$(ls -d "$INSTALL_DIR"/idea-IC-* 2>/dev/null | head -1)

  cat > /usr/share/applications/intellij-idea.desktop <<EOF
[Desktop Entry]
Name=IntelliJ IDEA Community
Exec=${IDEA_DIR}/bin/idea.sh
Icon=${IDEA_DIR}/bin/idea.png
Terminal=false
Type=Application
Categories=Development;IDE;
EOF

  log "Phase 7 complete — Launch: ${IDEA_DIR}/bin/idea.sh"
  warn "Install plugins manually on first launch: Lombok, CSV Editor, GitHub Copilot"
}

# =============================================================
# Phase 8: Environment Variables (system-wide)
# =============================================================
phase8_env() {
  log "=== Phase 8: Environment Variables ==="

  local JAVA_HOME_PATH
  JAVA_HOME_PATH="$(get_java_home)"

  local IDEA_DIR
  IDEA_DIR=$(ls -d "$INSTALL_DIR"/idea-IC-* 2>/dev/null | head -1 || echo "")

  cat > /etc/profile.d/spark-dev.sh <<EOF
# ── Spark Development Environment ────────────────────────────
export JAVA_HOME=${JAVA_HOME_PATH}
export HADOOP_HOME=${HADOOP_HOME}
export SPARK_HOME=${SPARK_HOME}
export HIVE_HOME=${HIVE_HOME}
export HADOOP_CONF_DIR=\${HADOOP_HOME}/etc/hadoop
export PYSPARK_PYTHON=python3
export PATH=\$PATH:\${JAVA_HOME}/bin:\${HADOOP_HOME}/bin:\${HADOOP_HOME}/sbin:\${SPARK_HOME}/bin:\${HIVE_HOME}/bin${IDEA_DIR:+:${IDEA_DIR}/bin}
EOF

  chmod 644 /etc/profile.d/spark-dev.sh

  # Source in all user profiles
  for rc in /root/.bashrc /home/*/.bashrc; do
    [[ -f "$rc" ]] && grep -q "spark-dev.sh" "$rc" || \
      echo 'source /etc/profile.d/spark-dev.sh' >> "$rc"
  done

  # Apply immediately for the rest of this script
  # shellcheck source=/dev/null
  source /etc/profile.d/spark-dev.sh

  log "Phase 8 complete"
}

# =============================================================
# Phase 9: Sample Project Templates
# =============================================================
phase9_templates() {
  log "=== Phase 9: Sample Project Templates ==="

  local TDIR="/opt/spark-templates"
  mkdir -p "$TDIR/pyspark" "$TDIR/java-spark/src/main/java/com/example"

  # ── PySpark word count ──────────────────────────────────────
  cat > "$TDIR/pyspark/word_count.py" <<'EOF'
from pyspark.sql import SparkSession

spark = SparkSession.builder \
    .appName("WordCount") \
    .master("local[*]") \
    .getOrCreate()

spark.sparkContext.setLogLevel("WARN")

data = ["Hello Spark", "Hello PySpark", "Spark is awesome"]
rdd = spark.sparkContext.parallelize(data)
counts = (rdd
          .flatMap(lambda line: line.split())
          .map(lambda word: (word, 1))
          .reduceByKey(lambda a, b: a + b))

print("\nWord counts:")
for word, count in sorted(counts.collect()):
    print(f"  {word}: {count}")

spark.stop()
EOF

  # ── Java Spark pom.xml ─────────────────────────────────────
  cat > "$TDIR/java-spark/pom.xml" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<project xmlns="http://maven.apache.org/POM/4.0.0"
         xmlns:xsi="http://www.w3.org/2001/XMLSchema-instance"
         xsi:schemaLocation="http://maven.apache.org/POM/4.0.0
           http://maven.apache.org/xsd/maven-4.0.0.xsd">
  <modelVersion>4.0.0</modelVersion>
  <groupId>com.example</groupId>
  <artifactId>spark-app</artifactId>
  <version>1.0-SNAPSHOT</version>

  <properties>
    <maven.compiler.source>17</maven.compiler.source>
    <maven.compiler.target>17</maven.compiler.target>
    <spark.version>${SPARK_VERSION}</spark.version>
  </properties>

  <dependencies>
    <dependency>
      <groupId>org.apache.spark</groupId>
      <artifactId>spark-core_2.12</artifactId>
      <version>\${spark.version}</version>
      <scope>provided</scope>
    </dependency>
    <dependency>
      <groupId>org.apache.spark</groupId>
      <artifactId>spark-sql_2.12</artifactId>
      <version>\${spark.version}</version>
      <scope>provided</scope>
    </dependency>
    <dependency>
      <groupId>org.projectlombok</groupId>
      <artifactId>lombok</artifactId>
      <version>1.18.30</version>
      <scope>provided</scope>
    </dependency>
  </dependencies>

  <build>
    <plugins>
      <plugin>
        <groupId>org.apache.maven.plugins</groupId>
        <artifactId>maven-shade-plugin</artifactId>
        <version>3.5.0</version>
        <executions>
          <execution>
            <phase>package</phase>
            <goals><goal>shade</goal></goals>
          </execution>
        </executions>
      </plugin>
    </plugins>
  </build>
</project>
EOF

  # ── Java WordCount ─────────────────────────────────────────
  cat > "$TDIR/java-spark/src/main/java/com/example/WordCount.java" <<'EOF'
package com.example;

import org.apache.spark.api.java.JavaRDD;
import org.apache.spark.api.java.JavaSparkContext;
import org.apache.spark.sql.SparkSession;

import java.util.Arrays;
import java.util.Map;

public class WordCount {
    public static void main(String[] args) {
        SparkSession spark = SparkSession.builder()
                .appName("WordCount")
                .master("local[*]")
                .getOrCreate();
        spark.sparkContext().setLogLevel("WARN");

        JavaSparkContext sc = new JavaSparkContext(spark.sparkContext());
        JavaRDD<String> lines = sc.parallelize(Arrays.asList(
                "Hello Spark", "Hello Java Spark", "Spark is powerful"
        ));

        Map<String, Long> counts = lines
                .flatMap(line -> Arrays.asList(line.split(" ")).iterator())
                .countByValue();

        System.out.println("\nWord counts:");
        counts.entrySet().stream()
                .sorted(Map.Entry.comparingByKey())
                .forEach(e -> System.out.println("  " + e.getKey() + ": " + e.getValue()));

        spark.stop();
    }
}
EOF

  chmod -R 755 "$TDIR"
  log "Phase 9 complete — Templates at $TDIR"
}

# =============================================================
# Phase 10: Verification
# =============================================================
phase10_verify() {
  log "=== Phase 10: Verification ==="

  source /etc/profile.d/spark-dev.sh 2>/dev/null || true

  echo ""
  info "Java:    $(java -version 2>&1 | head -1)"
  info "Hadoop:  $("$HADOOP_HOME/bin/hadoop" version 2>&1 | head -1)"
  info "Spark:   $("$SPARK_HOME/bin/spark-submit" --version 2>&1 | grep -m1 'version')"
  info "Hive:    $("$HIVE_HOME/bin/hive" --version 2>&1 | head -1)"
  info "MariaDB: $(mysql --version 2>&1 | head -1)"

  echo ""
  info "MariaDB sparkdb employee table:"
  mysql -u "$MARIADB_USER" -p"$MARIADB_PASS" "$MARIADB_DB" \
    -e "SELECT emp_id, name, salary FROM employee;" 2>/dev/null || warn "MariaDB query failed"

  echo ""
  info "PySpark smoke test:"
  python3 - <<'EOF' 2>/dev/null || warn "PySpark smoke test failed"
from pyspark.sql import SparkSession
spark = SparkSession.builder.appName("smoke").master("local").getOrCreate()
spark.sparkContext.setLogLevel("ERROR")
df = spark.createDataFrame([(1,"Alice",95000),(2,"Bob",88000)], ["id","name","salary"])
df.show()
spark.stop()
print("PySpark OK")
EOF

  echo ""
  log "============================================================"
  log " SETUP COMPLETE"
  log "============================================================"
  log " Hadoop:     $HADOOP_HOME"
  log " Spark:      $SPARK_HOME"
  log " Hive:       $HIVE_HOME"
  log " Templates:  /opt/spark-templates"
  log " MariaDB:    ${MARIADB_USER} / ${MARIADB_PASS}  →  ${MARIADB_DB}"
  log " Logs:       $LOG_FILE"
  log "------------------------------------------------------------"
  log " Next: source /etc/profile.d/spark-dev.sh  (or re-login)"
  log " IntelliJ plugins: Lombok, CSV Editor, GitHub Copilot"
  log "============================================================"
}

# =============================================================
# MAIN
# =============================================================
main() {
  log "Starting Spark Development Environment Setup (versions from $VERSIONS_FILE)"
log "  Hadoop=$HADOOP_VERSION  Spark=$SPARK_VERSION  Hive=$HIVE_VERSION  IntelliJ=$INTELLIJ_VERSION"

  phase1_prerequisites
  phase2_ssh
  phase3_hadoop
  phase4_spark
  phase5_hive
  phase6_mariadb
  phase7_intellij
  phase8_env
  phase9_templates
  phase10_verify
}

main "$@"
