#!/bin/bash -eu
#
# CI only (needs root and installs nginx): runs run/web-login against a real
# nginx with the shipped teslausb.nginx, without and with a login.
# Run: sudo bash tests/fork/web-login-ci.sh

cd "$(dirname "$0")/../.."
apt-get -qq update > /dev/null
apt-get -qq install -y nginx libnginx-mod-http-fancyindex apache2-utils curl > /dev/null
mkdir -p /var/www/html/cgi-bin /var/www/html/TeslaCam
echo ok > /var/www/html/index.html
cp teslausb-www/teslausb.nginx /etc/nginx/sites-enabled/default
systemctl start nginx 2> /dev/null || nginx
fails=0

function check () {
  if [ "$2" = "$3" ]
  then
    echo "ok    $1"
  else
    echo "FAIL  $1: want '$2', got '$3'"
    fails=$((fails + 1))
  fi
}

function status () {
  curl -s -o /dev/null -w '%{http_code}' "$@"
}

# no login set: served on the network without a login
true > /root/teslausb_setup_variables.conf
check "no login: web-login" "web login off (set WEB_USERNAME and WEB_PASSWORD to turn it on)" "$(bash run/web-login)"
nginx -s reload; sleep 1
check "no login: page" 200 "$(status http://127.0.0.1/)"
check "no login: TeslaCam" 200 "$(status http://127.0.0.1/TeslaCam/)"

# login set: 401 without it, 200 with it, password never on argv
user=tester
pass=$(head -c 12 /dev/urandom | base64 | tr -d '/+=')
printf "export WEB_USERNAME='%s'\nexport WEB_PASSWORD='%s'\n" "$user" "$pass" > /root/teslausb_setup_variables.conf
check "login: web-login" "web login on" "$(bash run/web-login)"
nginx -s reload; sleep 1
check "login: page without login" 401 "$(status http://127.0.0.1/)"
check "login: cgi-bin without login" 401 "$(status http://127.0.0.1/cgi-bin/)"
check "login: TeslaCam without login" 401 "$(status http://127.0.0.1/TeslaCam/)"
check "login: page with login" 200 "$(status -K - http://127.0.0.1/ <<< "user = \"$user:$pass\"")"
check "login: htpasswd mode" "640 root www-data" "$(stat -c '%a %U %G' /etc/nginx/.htpasswd)"

# a bad user name: refused, old login kept
printf "export WEB_USERNAME='a:b'\nexport WEB_PASSWORD='x'\n" > /root/teslausb_setup_variables.conf
check "bad user: refused" 1 "$(bash run/web-login > /dev/null 2>&1; echo $?)"
check "bad user: old login kept" 200 "$(status -K - http://127.0.0.1/ <<< "user = \"$user:$pass\"")"

if [ "$fails" -eq 0 ]
then
  echo "all passed"
else
  echo "$fails failed"
  exit 1
fi
