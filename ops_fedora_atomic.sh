#!/usr/bin/env bash
set -e

# #############################################################################
## Set Colors for echo messages
# #############################################################################
red=$(tput setaf 1)
green=$(tput setaf 2)
blue=$(tput setaf 4)
magenta=$(tput setaf 5)
cyan=$(tput setaf 6)
reset=$(tput sgr0)

echo "${green}####################################################${reset}"
echo "${green} Upgrade rpm-ostree${reset}"
echo "${green}####################################################${reset}"
rpm-ostree upgrade

echo "${green}####################################################${reset}"
echo "${green} Update flatpak appstream ${reset}"
echo "${green}####################################################${reset}"
flatpak update --appstream

echo "${green}####################################################${reset}"
echo "${green} Update flatpak${reset}"
echo "${green}####################################################${reset}"
flatpak update -y

echo "${green}####################################################${reset}"
echo "${green} Flatpak list $reset}"
echo "${green}####################################################${reset}"
flatpak list --app

echo "${green}####################################################${reset}"
echo "${green} rpm-ostree status${reset}"
echo "${green}####################################################${reset}"
rpm-ostree status
