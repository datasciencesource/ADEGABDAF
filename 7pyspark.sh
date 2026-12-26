#!/bin/bash
# 7pyspark.sh - Install PySpark (Apache Spark 3.5.8)
# Requires: 1hadoop.sh (Java 11, HDFS), 3connector.sh, 4mysql.sh
# Spark 3.5.x is used because Spark 4 does not support Java 11.

SPARK_VERSION=3.5.8
SPARK_PKG=spark-$SPARK_VERSION-bin-hadoop3
SPARK_URL=https://archive.apache.org/dist/spark/spark-$SPARK_VERSION/$SPARK_PKG.tgz
JAVA_HOME_PATH=$(ls -d /usr/lib/jvm/java-11-openjdk-* 2>/dev/null | head -n 1)
CONNECTOR_JAR=/opt/nifi/mysql-connector-j-8.4.0/mysql-connector-j-8.4.0.jar

# Same database settings as 4mysql.sh (used only for the test in step 8)
MYSQL_DB="dbtest"
MYSQL_USER="usertest"
MYSQL_PASSWORD="Admin1111"

if [ -z "$JAVA_HOME_PATH" ]; then
  echo "ERROR: Java 11 not found. Run 1hadoop.sh first."
  exit 1
fi

# 1. Install Python packages
sudo apt-get update -y
sudo apt-get install -y --no-install-recommends python3 python3-setuptools python3-numpy python3-pandas wget || exit 1

cd /opt || exit 1

# 2. Download and extract Spark (stop here if the download is broken)
if ! sudo wget -O $SPARK_PKG.tgz "$SPARK_URL" || ! sudo tar -zxf $SPARK_PKG.tgz; then
  echo "ERROR: Spark download or extraction failed. Run this script again."
  sudo rm -rf $SPARK_PKG $SPARK_PKG.tgz
  exit 1
fi

sudo rm -rf /usr/local/spark
sudo mv $SPARK_PKG /usr/local/spark
sudo rm -f $SPARK_PKG.tgz

# 3. Point Spark to Java, Python and Hadoop
sudo tee /usr/local/spark/conf/spark-env.sh > /dev/null <<EOF
export JAVA_HOME=$JAVA_HOME_PATH
export HADOOP_CONF_DIR=/usr/local/hadoop/etc/hadoop
export PYSPARK_PYTHON=/usr/bin/python3
export PYSPARK_DRIVER_PYTHON=/usr/bin/python3
EOF

# 4. Default settings (single machine, all CPU cores)
sudo tee /usr/local/spark/conf/spark-defaults.conf > /dev/null <<EOF
spark.master                     local[*]
spark.driver.extraJavaOptions    -Dio.netty.tryReflectionSetAccessible=true
spark.executor.extraJavaOptions  -Dio.netty.tryReflectionSetAccessible=true
EOF

# 5. Copy Connector/J from 3connector.sh
if [ -f "$CONNECTOR_JAR" ]; then
  sudo cp "$CONNECTOR_JAR" /usr/local/spark/jars/
  sudo chmod 644 /usr/local/spark/jars/mysql-connector-j-8.4.0.jar
else
  echo "WARNING: Connector/J not found. Run 3connector.sh, then run this script again."
fi

# 6. Environment variables (same style as 1hadoop.sh)
# Spark's sbin is not added to PATH because it has its own start-all.sh,
# which would conflict with Hadoop's start-all.sh.
touch ~/.bashrc
sed -i '/# SPARK_ENV_START/,/# SPARK_ENV_END/d' ~/.bashrc
cat <<EOF >> ~/.bashrc

# SPARK_ENV_START
export SPARK_HOME=/usr/local/spark
export PATH=\$PATH:\$SPARK_HOME/bin
# SPARK_ENV_END
EOF

sudo tee /etc/profile.d/spark.sh > /dev/null <<EOF
export SPARK_HOME=/usr/local/spark
export PATH=\$PATH:\$SPARK_HOME/bin
EOF
sudo chmod +x /etc/profile.d/spark.sh

# 7. Wrappers so the commands work immediately (no source ~/.bashrc needed)
for CMD in pyspark spark-submit; do
sudo tee /usr/local/bin/$CMD > /dev/null <<EOF
#!/bin/bash
export JAVA_HOME=$JAVA_HOME_PATH
export HADOOP_CONF_DIR=/usr/local/hadoop/etc/hadoop
export SPARK_HOME=/usr/local/spark
exec /usr/local/spark/bin/$CMD "\$@"
EOF
sudo chmod +x /usr/local/bin/$CMD
done

# 8. Verify: PySpark job, HDFS write/read, MySQL read
if timeout 60 hdfs dfs -ls / > /dev/null 2>&1; then HDFS_UP=1; else HDFS_UP=0; fi
if ls /usr/local/spark/jars/mysql-connector-j-*.jar > /dev/null 2>&1 && systemctl is-active --quiet mysql; then MYSQL_UP=1; else MYSQL_UP=0; fi

TEST_FILE=$(mktemp /tmp/pyspark_test_XXXXXX.py)
cat <<'EOF' > "$TEST_FILE"
import os
import sys
from pyspark.sql import SparkSession
from pyspark.sql.functions import udf

spark = SparkSession.builder.appName("7pyspark-verify").getOrCreate()
spark.sparkContext.setLogLevel("ERROR")
failed = False


def check(name, test, ready=True):
    global failed
    if not ready:
        print(f"[SKIP] {name}: service or connector not available")
        return
    try:
        print(f"[PASS] {name}: {test()}")
    except Exception as e:
        failed = True
        cause = e.java_exception.toString() if hasattr(e, "java_exception") else str(e)
        print(f"[FAIL] {name}: {(cause.splitlines() or [repr(e)])[0]}")


def job():
    double = udf(lambda x: x * 2, "long")
    total = spark.range(1, 101).select(double("id").alias("n")).groupBy().sum("n").first()[0]
    assert total == 10100, f"wrong result {total}"
    return f"Spark {spark.version}, Python {sys.version.split()[0]}"


def hdfs():
    path = "/tmp/pyspark_verify"
    spark.range(125).write.mode("overwrite").csv(path)
    count = spark.read.csv(path).count()
    jvm = spark.sparkContext._jvm
    fs = jvm.org.apache.hadoop.fs.FileSystem.get(spark.sparkContext._jsc.hadoopConfiguration())
    fs.delete(jvm.org.apache.hadoop.fs.Path(path), True)
    assert fs.getScheme() == "hdfs", "HDFS is not the default file system"
    assert count == 125, f"wrong count {count}"
    return "wrote and read 125 records"


def mysql():
    count = (
        spark.read.format("jdbc")
        .option("url", f"jdbc:mysql://localhost:3306/{os.environ['T_DB']}?allowPublicKeyRetrieval=true")
        .option("driver", "com.mysql.cj.jdbc.Driver")
        .option("dbtable", "table_stock")
        .option("user", os.environ["T_USER"])
        .option("password", os.environ["T_PASS"])
        .load()
        .count()
    )
    return f"table_stock has {count} records"


check("PySpark job", job)
check("HDFS", hdfs, os.environ["T_HDFS"] == "1")
check("MySQL", mysql, os.environ["T_MYSQL"] == "1")
spark.stop()
sys.exit(1 if failed else 0)
EOF

echo ""
echo "Testing PySpark..."
T_DB=$MYSQL_DB T_USER=$MYSQL_USER T_PASS=$MYSQL_PASSWORD T_HDFS=$HDFS_UP T_MYSQL=$MYSQL_UP \
  spark-submit "$TEST_FILE" 2> /tmp/7pyspark.log
RESULT=$?
rm -f "$TEST_FILE"

echo ""
if [ $RESULT -ne 0 ]; then
  echo "PySpark was installed, but a test failed. See /tmp/7pyspark.log"
  exit 1
fi

echo "PySpark installation completed."
echo "You do NOT need to run source ~/.bashrc."
echo ""
echo "Commands:"
echo "pyspark"
echo "spark-submit your_script.py"
