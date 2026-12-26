# hpc-cluster-tools RPM Packaging

The root `hpc-cluster-tools.spec` is portable across RHEL-family and SUSE
systems. `build-rpm.sh` creates the source archive and invokes `rpmbuild`.

## Prerequisites

RHEL-family:

```bash
sudo dnf install rpm-build
```

SUSE/openSUSE:

```bash
sudo zypper install rpm-build
```

## Build

```bash
cd /path/to/hpc-cluster-tools
./build-rpm.sh
```

The package is `noarch`. RPMs are written below `RPMS/RPMS/noarch/`.

## Install

RHEL-family:

```bash
sudo dnf install RPMS/RPMS/noarch/hpc-cluster-tools-*.noarch.rpm
```

SUSE/openSUSE:

```bash
sudo zypper install --allow-unsigned-rpm RPMS/RPMS/noarch/hpc-cluster-tools-*.noarch.rpm
```

## Verify

```bash
clstools --help
hpcclustertools --help
```

## Using `clstools`

`clstools` is the command-line interface for the toolkit. Run it without a
command, or use `--help`, to display the top-level help:

```bash
clstools
clstools --help
```

Use `clstools <command> --help` to display help for a command group:

```bash
clstools user --help
clstools health --help
```

### User and group management

```bash
sudo clstools user add alice --group hpc_users --sudo --home /home/alice
sudo clstools user add --username alice --group hpc_users --groups users,hpc_users --home /home/alice --shell /bin/bash --comment "HPC user" --sudo
sudo clstools user add
sudo clstools user remove alice
sudo clstools user remove --username alice --remove-home
sudo clstools user remove
sudo clstools user sudo-add alice
sudo clstools user sudo-add --username alice
sudo clstools user sudo-add
clstools user list

sudo clstools group add hpc_users --members alice,bob
sudo clstools group remove hpc_users
clstools group list
```

Running `clstools user add` without arguments prompts for the username, home
directory, supplementary groups, shell, and comment. Supplying all values in
one command skips the prompts. `--group` sets the primary group, while
`--groups` accepts a comma-separated list of supplementary groups.

Running `clstools user remove` without arguments prompts for the username and
whether to remove the user's home directory. `--username` supplies the username
without prompting, and `--remove-home` skips the home-directory prompt and
removes it. Without `--remove-home`, answering no preserves the home directory.

Running `clstools user sudo-add` without arguments prompts for the username.
The username can also be supplied positionally or with `--username`.

### Munge

```bash
sudo clstools munge setup
sudo clstools munge restart
clstools munge check
```

`munge setup` configures the head node and then installs the same Munge key
and configuration on every online SLURM compute node. It accepts `all`,
comma-separated node names, or numeric ranges, for example
`sudo clstools munge setup all` or
`sudo clstools munge setup node[01-04]`. The setup command requires root
privileges and passwordless SSH/sudo access to selected compute nodes.

`munge check` checks the head node and all online SLURM compute nodes when no
nodes are supplied. It accepts the same `all`, comma-separated, and range
syntax, for example `clstools munge check node01,node02`.

`munge restart` restarts Munge on the head node and all online SLURM compute
nodes when no nodes are supplied. It accepts `all`, comma-separated node names,
or numeric ranges, for example `sudo clstools munge restart all` or
`sudo clstools munge restart node[01-04]`. Compute-node restarts require
passwordless SSH/sudo access.

### Health and power

```bash
clstools health check
clstools health status
clstools health slurm
clstools health cpu
clstools health mem
clstools health disk
clstools health kernel
clstools health uptime

clstools power status
clstools power status all
clstools power status node01,node02
clstools power status 'node[01-04]'
clstools power reboot
clstools power reboot node01,node02
clstools power reboot node01 node02 --force
clstools power reboot 'node[00-12]'
clstools power reboot 'node[00-12]' node20,node21
clstools power reboot node01,'node[05-10]',node20
clstools power reboot 'node[00-12]' node20,node21 --force
clstools power shutdown-compute-nodes
clstools power shutdown-compute-nodes --force
sudo clstools power halt
sudo clstools power halt --force
```

`power status` reports the management node and selected compute nodes. With no
arguments or with `all`, it reports the management node and every node known to
SLURM, including nodes that are currently offline. It supports comma-separated
nodes and numeric ranges. SSH success is reported as `on (SSH reachable)`;
SSH failure is reported as `unknown (SSH unreachable)` because SSH cannot prove
that a node is physically powered off.

`shutdown-compute-nodes` queries SLURM for online nodes in `idle`, `alloc`, `mix`,
`comp`, or `drain` states and sends each node a graceful `shutdown -h now` request over
SSH. It uses `HPC_ADMIN_USER` when set; otherwise, it uses the current local
username. The local hostname and `HPC_CLUSTER_HOST` are always excluded, so
the management/head node is never shut down. The command asks for confirmation
unless `--force` is supplied.

`health check` checks the local management/head node and every online SLURM
compute node. Compute nodes are discovered in `idle`, `alloc`, `mix`, `comp`,
or `drain` states and checked over SSH using `clstools health check-local`.
The management/head node is excluded automatically.

`health cpu`, `health mem`, and `health disk` check the management/head node
and every online SLURM compute node when no nodes are supplied. Node names can
be comma-separated or use a numeric range, and multiple values can be combined,
for example `clstools health cpu node01,node02` or
`clstools health mem node[01-04] node08`. `health disk` accepts an optional
path after the node arguments, for example `clstools health disk node[01-04] /var`.

`health kernel` checks kernel and HPC tuning information on the management/head
node and every online SLURM compute node when no nodes are supplied. It accepts
`all`, comma-separated node names, or numeric ranges, for example
`clstools health kernel all` or `clstools health kernel node[01-04]`.

`health uptime` shows uptime, current time, and OS information on the
management/head node and every online SLURM compute node when no nodes are
supplied. It accepts `all`, comma-separated node names, or numeric ranges,
for example `clstools health uptime all` or
`clstools health uptime node[01-04]`.

`reboot` prompts for one or more compute nodes when none are supplied. Node
names can be comma-separated, provided as separate arguments, or use a numeric
range such as `node[00-12]`. Specific nodes and ranges can be combined in the
same command, for example `node[00-12] node20,node21`. The local hostname and
`HPC_CLUSTER_HOST` are rejected, so the management/head node cannot be
rebooted. The command asks for confirmation unless `--force` is supplied;
for example, `node[00-12] node20,node21 --force` skips confirmation while
still applying the same node validation and management-node protection.

`halt` first queries SLURM and asks for confirmation before halting all online
compute nodes. It then asks for a separate confirmation before halting the
local management/head node. `--force` skips both confirmations. If a compute
node halt fails, the management node is not halted.

### Configuration

```bash
clstools configure list
clstools configure generate
clstools configure generate --customize
clstools configure generate --default
clstools configure update
clstools configure update hpcclustertools.conf
```

The toolkit loads `/etc/hpcclustertools/hpcclustertools.conf` when installed.
Set `HPC_CLUSTER_TOOLS_CONFIG` to use a different configuration file:

```bash
HPC_CLUSTER_TOOLS_CONFIG=/path/to/hpcclustertools.conf clstools health check
```

`configure generate` asks whether to customize the configuration now. Answer
no to create the default file for editing later. Use `--customize` to prompt for
all settings immediately, or `--default` to create the default file without
prompts.

`configure update` prompts for a configuration filename when one is not
supplied, then asks which setting to change. It walks through the target host,
compute nodes, admin username, SLURM partition, timeout, SLURM enablement,
and health-check interval.

The package installs:

- `/usr/bin/hpcclustertools`
- `/usr/bin/clstools`
- `%{_libdir}/hpcclustertools/libexec/*.sh`
- `/etc/hpcclustertools/hpcclustertools.conf`

The configuration file is marked `%config(noreplace)` so upgrades preserve
administrator changes.
