#!/usr/bin/env bash
set -euo pipefail

# Install and enable Nginx
sudo apt-get update -y
sudo apt-get install -y nginx
sudo systemctl enable --now nginx

# Reconfigure default site from port 80 to 8080 (matching ALB Target Group)
sudo sed -i \
  's/listen 80 default_server;/listen 8080 default_server;/; s/listen \[::\]:80 default_server;/listen [::]:8080 default_server;/' \
  /etc/nginx/sites-available/default

# Fetch Availability Zone via IMDSv2 for dynamic verification
TOKEN=$(curl -sX PUT "http://169.254.169.254/latest/api/token" \
  -H "X-aws-ec2-metadata-token-ttl-seconds: 21600")
AZ=$(curl -s -H "X-aws-ec2-metadata-token: $TOKEN" \
  http://169.254.169.254/latest/meta-data/placement/availability-zone)

echo "<h1>Hello from Private EC2 - ${AZ}</h1>" | sudo tee /var/www/html/index.html > /dev/null

# Validate config and restart
sudo nginx -t
sudo systemctl restart nginx
