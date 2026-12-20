
#!/bin/bash
# 6sqoop.sh - Install Sqoop 1.4.7
# Requires: 1hadoop.sh, 3connector.sh, 4mysql.sh

SQOOP_PKG=sqoop-1.4.7.bin__hadoop-2.6.0
JAVA_HOME_PATH=$(ls -d /usr/lib/jvm/java-11-openjdk-* 2>/dev/null | head -n 1)
CONNECTOR_JAR=/opt/nifi/mysql-connector-j-8.4.0/mysql-connector-j-8.4.0.jar

cd /opt || exit

# 1. Download Sqoop and merge into /usr/local/sqoop (keeps any jar already in lib/)
sudo wget -O $SQOOP_PKG.tar.gz https://archive.apache.org/dist/sqoop/1.4.7/$SQOOP_PKG.tar.gz
sudo tar -zxf $SQOOP_PKG.tar.gz
sudo mkdir -p /usr/local/sqoop
sudo cp -r $SQOOP_PKG/* /usr/local/sqoop/
sudo rm -rf $SQOOP_PKG $SQOOP_PKG.tar.gz

# 2. Point Sqoop to Hadoop
sudo tee /usr/local/sqoop/conf/sqoop-env.sh > /dev/null <<EOF
export HADOOP_COMMON_HOME=/usr/local/hadoop
export HADOOP_MAPRED_HOME=/usr/local/hadoop
EOF

# 3. Add commons-lang 2.6 (required by Sqoop 1.4.7)
sudo wget -O commons-lang-2.6-bin.tar.gz https://archive.apache.org/dist/commons/lang/binaries/commons-lang-2.6-bin.tar.gz
sudo tar -zxf commons-lang-2.6-bin.tar.gz
sudo cp commons-lang-2.6/commons-lang-2.6.jar /usr/local/sqoop/lib/
sudo rm -rf commons-lang-2.6 commons-lang-2.6-bin.tar.gz

# 4. Copy Connector/J from 3connector.sh
if [ -f "$CONNECTOR_JAR" ]; then
  sudo cp "$CONNECTOR_JAR" /usr/local/sqoop/lib/
elif ls /usr/local/sqoop/lib/mysql-connector-j-*.jar >/dev/null 2>&1; then
  echo "Connector/J already in /usr/local/sqoop/lib"
else
  echo "WARNING: Connector/J not found. Run 3connector.sh first."
fi

# 5. Environment variables (same style as 1hadoop.sh)
sed -i '/# SQOOP_ENV_START/,/# SQOOP_ENV_END/d' ~/.bashrc
cat <<EOF >> ~/.bashrc

# SQOOP_ENV_START
export SQOOP_HOME=/usr/local/sqoop
export PATH=\$PATH:\$SQOOP_HOME/bin
# SQOOP_ENV_END
EOF

sudo tee /etc/profile.d/sqoop.sh > /dev/null <<EOF
export SQOOP_HOME=/usr/local/sqoop
export PATH=\$PATH:\$SQOOP_HOME/bin
EOF
sudo chmod +x /etc/profile.d/sqoop.sh

# 6. Wrapper so 'sqoop' works immediately (no source ~/.bashrc needed)
sudo tee /usr/local/bin/sqoop > /dev/null <<EOF
#!/bin/bash
export JAVA_HOME=$JAVA_HOME_PATH
export HADOOP_HOME=/usr/local/hadoop
export HADOOP_COMMON_HOME=/usr/local/hadoop
export HADOOP_MAPRED_HOME=/usr/local/hadoop
export HADOOP_CONF_DIR=/usr/local/hadoop/etc/hadoop
export SQOOP_HOME=/usr/local/sqoop
export PATH=/usr/local/sqoop/bin:/usr/local/hadoop/bin:\$PATH
exec /usr/local/sqoop/bin/sqoop "\$@"
EOF
sudo chmod +x /usr/local/bin/sqoop

# 7. Verify
ls /usr/local/sqoop/lib | grep -E "commons-lang|mysql-connector"
sqoop version

# 8. Test the connection to dbtest (from 4mysql.sh)
sqoop list-tables \
  --connect jdbc:mysql://localhost:3306/dbtest \
  --username usertest --password Admin1111 \
  --driver com.mysql.cj.jdbc.Driver

echo ""
echo "Sqoop installation completed."
echo "You do NOT need to run source ~/.bashrc."
