#!/bin/bash
set -e

product_name=$(sed -nE 's/^[[:space:]]*ProjectName[[:space:]]*=[[:space:]]*"([^"]+)".*/\1/p' ../bb_config/config.go | head -n1)
Product_version_key="ProjectVersion"
VersionFile=../bb_config/config.go
CURRENT_VERSION=$(sed -nE "s/^[[:space:]]*${Product_version_key}[[:space:]]*=[[:space:]]*\"([^\"]+)\".*/\\1/p" "$VersionFile" | head -n1)

if [[ -z "$product_name" || -z "$CURRENT_VERSION" ]]; then
    echo "failed to read ProjectName or ProjectVersion from ${VersionFile}" >&2
    exit 1
fi

build_path=../build
RUN_MODE=release

UPLOAD_TMP_DIR=upload_tmp_dir

extend_app_names=()

OS_TYPE="Unknown"
GetOSType(){
    uNames=`uname -s`
    osName=${uNames: 0: 4}
    if [ "$osName" == "Darw" ] # Darwin
    then
        OS_TYPE="Darwin"
    elif [ "$osName" == "Linu" ] # Linux
    then
        OS_TYPE="Linux"
    elif [ "$osName" == "MING" ] # MINGW, windows, git-bash
    then
        OS_TYPE="Windows"
    else
        OS_TYPE="Unknown"
    fi
}
GetOSType


function build_bb_sdk_client() {

}

function build_bb_sdk_servers() {

}

function build_bb_sdks() {

}

build_bb_sdks