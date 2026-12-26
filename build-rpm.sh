#!/bin/bash

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SPEC_FILE="$SCRIPT_DIR/hpc-cluster-tools.spec"
RPM_ROOT="$SCRIPT_DIR/RPMS"
SOURCE_DIR="$RPM_ROOT/SOURCES"
SOURCE_NAME="hpc-cluster-tools-1.0.0"

echo "========================================"
echo "hpc-cluster-tools RPM Build Script"
echo "========================================"

if [[ ! -f "$SPEC_FILE" ]]; then
    echo "ERROR: Spec file not found at $SPEC_FILE"
    exit 1
fi

REQUIRED_FILES=(
    "$SCRIPT_DIR/bin/hpcclustertools"
    "$SCRIPT_DIR/bin/clstools"
    "$SCRIPT_DIR/lib/configure.sh"
    "$SCRIPT_DIR/lib/health.sh"
    "$SCRIPT_DIR/lib/munge.sh"
    "$SCRIPT_DIR/lib/power.sh"
    "$SCRIPT_DIR/lib/user_group.sh"
    "$SCRIPT_DIR/config/hpcclustertools.conf"
)

MISSING=0
for file in "${REQUIRED_FILES[@]}"; do
    if [[ -f "$file" ]]; then
        echo "  ✓ $(basename "$file")"
    else
        echo "  ✗ $file MISSING"
        MISSING=1
    fi
done

if [[ "$MISSING" -eq 1 ]]; then
    echo "ERROR: One or more required source files are missing."
    exit 1
fi

echo ""
echo "Creating source archive..."
mkdir -p "$SOURCE_DIR" "$RPM_ROOT/BUILD" "$RPM_ROOT/RPMS" "$RPM_ROOT/SRPMS"
rm -rf "$SOURCE_DIR/$SOURCE_NAME"
rm -f "$SOURCE_DIR/$SOURCE_NAME.tar.gz"

mkdir -p "$SOURCE_DIR/$SOURCE_NAME/bin"
mkdir -p "$SOURCE_DIR/$SOURCE_NAME/lib"
mkdir -p "$SOURCE_DIR/$SOURCE_NAME/config"

cp "$SCRIPT_DIR/bin/hpcclustertools" "$SOURCE_DIR/$SOURCE_NAME/bin/"
cp "$SCRIPT_DIR/bin/clstools" "$SOURCE_DIR/$SOURCE_NAME/bin/"
cp "$SCRIPT_DIR/lib/"*.sh "$SOURCE_DIR/$SOURCE_NAME/lib/"
cp "$SCRIPT_DIR/config/hpcclustertools.conf" "$SOURCE_DIR/$SOURCE_NAME/config/"

tar -czf "$SOURCE_DIR/$SOURCE_NAME.tar.gz" -C "$SOURCE_DIR" "$SOURCE_NAME"
echo "Created $SOURCE_DIR/$SOURCE_NAME.tar.gz"

if ! command -v rpmbuild &>/dev/null; then
    echo "ERROR: rpm-build is not installed."
    echo "RHEL: dnf install rpm-build"
    echo "SUSE: zypper install rpm-build"
    exit 1
fi

echo ""
echo "Building RPM..."
rpmbuild \
    --define "_sourcedir $SOURCE_DIR" \
    --define "_builddir $RPM_ROOT/BUILD" \
    --define "_rpmdir $RPM_ROOT/RPMS" \
    --define "_srcrpmdir $RPM_ROOT/SRPMS" \
    -ba "$SPEC_FILE"

echo ""
echo "Built RPMs:"
find "$RPM_ROOT/RPMS" -type f -name 'hpc-cluster-tools*.rpm' -print

echo ""
echo "After installation:"
echo "  clstools --help"
