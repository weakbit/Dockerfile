#!/usr/bin/env bash

IMAGE_FAMILY=$(docker-image-info family)

case "$IMAGE_FAMILY" in
    Debian|Ubuntu)
        apt-install openssh-server
        ;;

    Alpine)
        apk-install openssh
        ;;
esac

# Package installation can generate host keys. Never bake them into the image;
# the SSH service creates missing keys when the container starts.
rm -f -- /etc/ssh/ssh_host_*_key /etc/ssh/ssh_host_*_key.pub
