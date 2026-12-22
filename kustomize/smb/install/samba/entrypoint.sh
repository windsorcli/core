#!/bin/sh
set -eu

mkdir -p /state/private /state/lock /state/state /state/cache /state/run /state/ncalrpc

cat > /state/smb.conf <<CONF
[global]
  server role = standalone server
  security = user
  map to guest = never
  restrict anonymous = 2
  passdb backend = tdbsam:/state/private/passdb.tdb
  private dir = /state/private
  lock directory = /state/lock
  state directory = /state/state
  cache directory = /state/cache
  pid directory = /state/run
  ncalrpc dir = /state/ncalrpc
  smb ports = 4450
  disable netbios = yes
  load printers = no
  printing = bsd
  printcap name = /dev/null
  disable spoolss = yes
  server min protocol = SMB2_10
  smb encrypt = desired
  unix extensions = no
  vfs objects = catia fruit streams_xattr
  fruit:metadata = stream
  fruit:model = MacSamba
  fruit:posix_rename = yes
  fruit:veto_appledouble = no
  fruit:nfs_aces = no
  fruit:wipe_intentionally_left_blank_rfork = yes
  fruit:delete_empty_adfiles = yes

[${SHARE_NAME}]
  path = /data
  read only = ${READ_ONLY}
  guest ok = no
  valid users = ${SMB_USER}
  create mask = 0664
  directory mask = 0775
CONF

printf '%s\n%s\n' "$SMB_PASSWORD" "$SMB_PASSWORD" | pdbedit -s /state/smb.conf -a -u "$SMB_USER" -t > /dev/null

exec smbd --foreground --no-process-group --debug-stdout -s /state/smb.conf
