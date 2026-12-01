#!/usr/bin/env bash
rpm-ostree upgrade
flatpak update -y
flatpak list --app
flatpak update --appstream
flatpak update
rpm-ostree status
