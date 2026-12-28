#!/bin/sh
# Shows the nas's folder ~/nas on this machine, also as ~/nas. The wiki and the books are there
# once for all machines; ~/vimwiki and ~/Books lead to them.
# sshfs connects when the folder is first opened and again after a lost connection, so this can
# run at login before the network is up. With the nas away, opening it fails after five seconds.
# attr_timeout=0: else a file that was just replaced on the nas is read only up to its old length.

# Only a machine that knows the nas ("Host nas" in ~/.ssh/config) has this folder.
command -v sshfs > /dev/null 2>&1 || exit 0
ssh -G nas 2> /dev/null | grep -qx 'hostname nas' && exit 0

mkdir -p "$HOME/nas"
mountpoint -q "$HOME/nas" || sshfs nas:nas "$HOME/nas" \
	-o delay_connect,reconnect,follow_symlinks,BatchMode=yes \
	-o ConnectTimeout=5,ServerAliveInterval=5,ServerAliveCountMax=3,attr_timeout=0

link() { # NAME FOLDER: an empty folder makes room for the link, one with files in it stays
	[ -L "$HOME/$1" ] && return
	rmdir "$HOME/$1" 2> /dev/null
	[ -e "$HOME/$1" ] || ln -s "nas/$2" "$HOME/$1"
}
link vimwiki vimwiki
link Books media/books
