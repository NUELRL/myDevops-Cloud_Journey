#!/bin/bash
set -Eeuo pipefail

LOG_FILE="/var/log/nexus-tooling-setup.log"
exec > >(tee -a "$LOG_FILE") 2>&1

echo "===== NEXUS TOOLING SETUP STARTED ====="

# Application configuration
REPO_URL="https://github.com/NUELRL/tooling.git"
APP_DIR="/opt/tooling"
WEB_ROOT="/var/www/html"

# Cloud SQL configuration

# This is just for learning purposes; I would never hardcode sensitive info in startup scripts
DB_HOST="34.35.102.76"
DB_NAME="tooling"
DB_USER="tooling_app"
DB_PASSWORD="Tooling@123"
DB_PORT="3306"

# 1. Install dependencies
export DEBIAN_FRONTEND=noninteractive

apt-get update

apt-get install -y \
    apache2 \
    git \
    php \
    libapache2-mod-php \
    php-mysql \
    php-cli \
    rsync

# 2. Download application source
if [ ! -d "$APP_DIR/.git" ]; then
    git clone --depth 1 "$REPO_URL" "$APP_DIR"
else
    git -C "$APP_DIR" pull --ff-only
fi

# 3. Deploy application files
mkdir -p "$WEB_ROOT"
rsync -a --delete "$APP_DIR/html/" "$WEB_ROOT/"

# 4. Update functions.php automatically
export DB_HOST DB_NAME DB_USER DB_PASSWORD DB_PORT

python3 <<'PY'
import os
from pathlib import Path

file = Path("/var/www/html/functions.php")
content = file.read_text()

old = "$db = mysqli_connect('mysql.tooling.svc.cluster.local', 'admin', 'admin', 'tooling');"

host = os.environ["DB_HOST"]
name = os.environ["DB_NAME"]
user = os.environ["DB_USER"]
password = os.environ["DB_PASSWORD"]
port = os.environ["DB_PORT"]

def php_string(value):
    return "'" + value.replace("\\", "\\\\").replace("'", "\\'") + "'"

new = f"""
// Cloud SQL connection configured by startup script
$db = mysqli_init();

mysqli_ssl_set($db, NULL, NULL, NULL, NULL, NULL);

mysqli_real_connect(
    $db,
    {php_string(host)},
    {php_string(user)},
    {php_string(password)},
    {php_string(name)},
    {port},
    NULL,
    MYSQLI_CLIENT_SSL
);
"""

if old in content:
    content = content.replace(old, new.strip(), 1)
elif "// Cloud SQL connection configured by startup script" not in content:
    raise SystemExit("Original database connection not found. Aborting.")

file.write_text(content)
PY

unset DB_PASSWORD

# 5. Configure Apache virtual host
cat > /etc/apache2/sites-available/tooling.conf <<'EOF'
<VirtualHost *:80>
    ServerName tooling.nuelrl.site
    DocumentRoot /var/www/html

    <Directory /var/www/html>
        Options FollowSymLinks
        AllowOverride All
        Require all granted
    </Directory>

    ErrorLog ${APACHE_LOG_DIR}/tooling-error.log
    CustomLog ${APACHE_LOG_DIR}/tooling-access.log combined
</VirtualHost>
EOF

# 6. Enable Apache configuration
a2enmod rewrite
a2dissite 000-default.conf || true
a2ensite tooling.conf

# 7. Set permissions
chown -R www-data:www-data "$WEB_ROOT"

# 8. Validate and start Apache
apache2ctl configtest

systemctl enable apache2
systemctl restart apache2

echo "===== NEXUS TOOLING SETUP COMPLETED ====="
issues with this scirpt
