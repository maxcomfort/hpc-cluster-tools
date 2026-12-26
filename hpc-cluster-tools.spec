Name:           hpc-cluster-tools
Version:        1.0.0
Release:        1
Summary:        HPC cluster management toolkit
License:        LGPL-3.0
URL:            https://github.com/maxcomfort/hpc-cluster-tools
Source0:        hpc-cluster-tools-1.0.0.tar.gz
BuildArch:      noarch

BuildRequires:  bash
Requires:       bash

%description
The HPC Cluster Management Toolkit provides a unified interface for managing
high-performance computing clusters on RHEL and SUSE systems.

%prep
%setup -q

%build
# Shell scripts require no compilation.

%install
rm -rf %{buildroot}
install -d %{buildroot}%{_bindir}
install -d %{buildroot}%{_libdir}/hpcclustertools/libexec
install -d %{buildroot}%{_sysconfdir}/hpcclustertools

install -m 0755 bin/hpcclustertools %{buildroot}%{_bindir}/hpcclustertools
install -m 0755 bin/clstools %{buildroot}%{_bindir}/clstools

install -m 0755 lib/*.sh %{buildroot}%{_libdir}/hpcclustertools/libexec/
install -m 0644 config/hpcclustertools.conf %{buildroot}%{_sysconfdir}/hpcclustertools/hpcclustertools.conf

sed -i 's|$BASE_DIR/lib|%{_libdir}/hpcclustertools/libexec|' %{buildroot}%{_bindir}/hpcclustertools
sed -i 's|$BASE_DIR/config/hpcclustertools.conf|%{_sysconfdir}/hpcclustertools/hpcclustertools.conf|' %{buildroot}%{_bindir}/hpcclustertools

%files
%{_bindir}/hpcclustertools
%{_bindir}/clstools
%config(noreplace) %{_sysconfdir}/hpcclustertools/hpcclustertools.conf
%{_libdir}/hpcclustertools/libexec/*.sh

%changelog
* Thu Dec 24 2026 HPC Cluster Tools <noreply@example.invalid> - 1.0.0-1
- Initial portable RHEL/SUSE package
