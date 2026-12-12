# The connector push drops the executable bit on scripts/make-ipa.sh, so that path is a
# symlink to /usr/bin/make and this Makefile runs the real wrapper with zsh explicitly.
all:
	zsh scripts/build-custom-ipa.sh
