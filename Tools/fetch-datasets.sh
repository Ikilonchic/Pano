#!/bin/sh
# Downloads the open photo sets used by the dataset tests (PanoTests/DatasetTests.swift) and the bench into
# Datasets/ (about 460 MB to download, 700 MB unpacked). The sets belong to their authors and are not part
# of this repository; see README.md for the references.
#
#   PASSTA    Meneghetti G., Danelljan M., Felsberg M., Nordberg K., SCIA 2015 (Lunch Room Blue, Synthetic)
#   OpenPano  Wu Y., example data of release 0.1
set -eu
cd "$(dirname "$0")/.."
mkdir -p Datasets/downloads Datasets/passta Datasets/openpano

fetch() {
    [ -f "Datasets/downloads/$2" ] || curl -fL --retry 3 -o "Datasets/downloads/$2" "$1"
}

for set in LunchRoomBlue Synthetic; do
    if [ ! -d "Datasets/passta/$set/$set" ]; then
        fetch "https://cvl.isy.liu.se/research/datasets/passta/$set.zip" "$set.zip"
        mkdir -p "Datasets/passta/$set"
        unzip -q -o "Datasets/downloads/$set.zip" -d "Datasets/passta/$set"
    fi
done

if [ ! -d Datasets/openpano/example-data ]; then
    fetch "https://github.com/ppwwyyxx/OpenPano/releases/download/0.1/example-data.tgz" example-data.tgz
    tar -xzf Datasets/downloads/example-data.tgz -C Datasets/openpano
fi

echo "Photo sets are in $(pwd)/Datasets"
