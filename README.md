# Network Management Tool

A Linux-based network management tool that simplifies network administration through an interactive **Text User Interface (TUI)**. It provides functionality for network configuration, firewall management using nftables, Open vSwitch (OVS) management, and real-time network monitoring.

## Table of Contents

- [Features](#features)
- [Prerequisites](#prerequisites)
- [Installation](#installation)
- [Network Configuration](#phase-1-network-configuration)
- [Firewall Management](#phase-2-firewall-management-with-nftables)
- [Open vSwitch Management](#phase-3-open-vswitch-ovs-management)
- [Network Monitoring](#phase-4-network-monitoring)
- [Initialization](#initialization-of-nftables-and-open-vswitch)
- [Logging and Debugging](#logging-and-debugging)
- [Important Warnings](#important-warnings)

## Features

- Configure DNS servers and hostnames.
- Set static IP addresses or enable DHCP.
- Add and delete network routes.
- Manage firewall rules using nftables.
- Configure NAT and DNAT rules.
- Create and manage Open vSwitch bridges and ports.
- Configure VLAN interfaces and trunk/access modes.
- Monitor network traffic and bandwidth.
- View network interface details and protocol statistics.
- Log important operations for debugging.

## Prerequisites

The following packages and tools are required:

| Package / Tool | Purpose |
|---|---|
| `bash` | Runs the main script |
| `dialog` | Provides the interactive menu |
| `nftables` | Firewall management |
| `openvswitch-switch` | Open vSwitch management |
| `network-manager` / `nmcli` | Network connection management |
| `ethtool` | Retrieves interface information |
| `ip` | Linux network configuration tools |

On Debian-based distributions, install the dependencies with:

```bash
sudo apt update
sudo apt install dialog nftables openvswitch-switch network-manager ethtool iproute2
```

## Installation

1. Clone or download the repository.
2. Make sure the `.dialogrc` configuration file is in the same directory as the script.
3. Make the script executable:

```bash
chmod +x "NetPilot.sh"
```

4. Run the script:

```bash
./"NetPilot.sh"
```

Some operations require administrative privileges. Run the tool with appropriate permissions when necessary.

## Phase 1: Network Configuration

This phase provides tools for configuring network interfaces and managing basic network settings.

### Menu Options

- Change DNS
- Change Hostname
- Set Static IP
- Enable DHCP
- Add/Delete Network Routes

### 1. Change DNS

Allows users to change the DNS server assigned to a network interface, either temporarily or permanently.

**Steps:**

1. Select **Change DNS** from the Network Configuration menu.
2. Choose the network interface.
3. Enter the new DNS server IP address.
4. Choose whether the change should be permanent.

**Example:**

```text
Enter new DNS Server: 8.8.8.8
```

### 2. Change Hostname

Changes the system's hostname.

**Steps:**

1. Select **Change Hostname**.
2. Enter the desired hostname.

**Example:**

```text
Enter new Hostname: MyServer
```

### 3. Set Static IP

Allows users to assign a static IP address to a network interface.

**Steps:**

1. Select **Set Static IP**.
2. Choose the network interface.
3. Enter the IP address and subnet mask in CIDR notation.
4. Choose whether the configuration should be permanent.

**Example:**

```text
IP Address: 192.168.1.10
Subnet Mask: /24
```

### 4. Enable DHCP

Enables DHCP for a network interface so that it can automatically obtain its IP configuration.

**Steps:**

1. Select **Enable DHCP**.
2. Choose the network interface.
3. Confirm whether the change should be permanent.

### 5. Add/Delete Network Routes

Allows users to add or delete routes in the routing table.

**Steps:**

1. Select **Add/Delete Network Routes**.
2. Choose whether to add or delete a route.
3. To add a route, enter the destination network, gateway, and interface.

**Example:**

```text
Destination Network: 192.168.10.0/24
Gateway: 192.168.1.1
```

## Phase 2: Firewall Management with nftables

This phase provides an interactive way to configure firewall rules using nftables templates.

### Menu Options

- Connection Tracking Rules
- ICMP Rules
- IP Rules
- Masquerade (NAT) Rules
- DNAT Rules
- Custom Rules
- Set Default Chain Policy

### 1. Connection Tracking Rules

Creates rules based on the state of network connections, such as established, new, and related connections.

**Example:**

```bash
nft add rule inet filter input ct state established accept
```

### 2. ICMP Rules

Allows users to configure rules for ICMP traffic, including ping requests and destination-unreachable messages.

**Example:**

```bash
nft add rule inet filter input ip saddr 192.168.1.0/24 icmp type echo-request accept
```

### 3. IP Rules

Creates rules to control traffic based on IP addresses, protocols, and ports.

**Example:**

```bash
nft add rule inet filter input ip saddr 192.168.1.0/24 tcp dport 22 accept
```

### 4. Masquerade (NAT) Rules

Configures source NAT using masquerading, commonly used when allowing devices on a private network to access external networks.

**Example:**

```bash
nft add rule ip nat postrouting ip saddr 192.168.1.0/24 masquerade
```

### 5. DNAT Rules

Destination NAT (DNAT) allows incoming traffic to be forwarded to another IP address or port.

**Example:**

```bash
nft add rule ip nat prerouting ip saddr 192.168.1.10 ip daddr 192.168.1.100 tcp dport 80 dnat to 192.168.1.101:8080
```

### 6. Custom Rules

Allows advanced users to enter their own nftables rules manually.

This provides flexibility for firewall configurations that are not covered by the predefined templates.

### 7. Set Default Chain Policy

Allows users to configure the default policy of supported firewall chains, such as `accept` or `drop`.

**Example:**

```bash
nft chain inet filter input { policy drop \; }
```

Be careful when changing default policies because an incorrect firewall configuration can block network traffic or remote access.

## Phase 3: Open vSwitch (OVS) Management

This phase provides functionality for managing Open vSwitch bridges, ports, and VLAN configurations.

### Menu Options

- Add/Remove Bridge
- Add/Remove Port from Bridge
- Toggle Port State
- Configure Port Mode (Trunk/Access)
- Create VLAN Interface
- Set IP on VLAN Interface

### 1. Add Bridge

Creates a new Open vSwitch bridge.

**Steps:**

1. Select **Add Bridge**.
2. Enter the bridge name.
3. The bridge will be created and activated.

### 2. Remove Bridge

Deletes an existing Open vSwitch bridge.

**Steps:**

1. Select **Remove Bridge**.
2. Choose the bridge to delete.
3. Confirm the deletion.

### 3. Add Port to Bridge

Adds a network interface to an Open vSwitch bridge.

When adding an interface, the script removes its existing IPv4 and IPv6 addresses and disables automatic IP assignment to prevent configuration conflicts.

**Steps:**

1. Select **Add Port to Bridge**.
2. Choose the bridge.
3. Select the network interface.
4. The interface configuration is modified and the port is added to the bridge.

**Example of the configuration behavior:**

```bash
nmcli connection modify "$connection_name" \
    ipv4.addresses "" \
    ipv4.method disabled \
    ipv6.addresses "" \
    ipv6.method disabled
```

### 4. Remove Port from Bridge

Removes a port from an existing Open vSwitch bridge.

**Steps:**

1. Select **Remove Port from Bridge**.
2. Choose the bridge.
3. Select the port to remove.

### 5. Toggle Port State

Changes the state of an OVS port.

**Steps:**

1. Select **Toggle Port State**.
2. Choose the bridge and port.
3. Set the port to either `up` or `down`.

### 6. Configure Port Mode (Trunk/Access)

Configures a port as either a trunk or access port.

- **Trunk mode:** Allows multiple VLANs to pass through a port. Users can specify the allowed VLAN IDs.
- **Access mode:** Assigns the port to a single VLAN.

**Steps:**

1. Select **Configure Port Mode**.
2. Choose the interface.
3. Select trunk or access mode.
4. Enter the appropriate VLAN IDs.

### 7. Create VLAN Interface

Creates a VLAN interface on an Open vSwitch bridge.

**Steps:**

1. Select **Create VLAN Interface**.
2. Enter the VLAN interface name.
3. Enter the VLAN ID.
4. The VLAN interface will be created on the selected bridge.

### 8. Set IP on VLAN Interface

Assigns an IP address to a VLAN interface.

**Steps:**

1. Select **Set IP on VLAN Interface**.
2. Choose the VLAN interface.
3. Enter the IP address and subnet mask.

## Phase 4: Network Monitoring

This phase provides information about network interfaces, traffic, protocol statistics, IP addresses, and bandwidth usage.

### Menu Options

- Show Interface Details
- Monitor Traffic
- Show Protocol Statistics
- Show IP Addresses
- Show Bandwidth

### 1. Show Interface Details

Displays information about network interfaces, including:

- Interface status (`UP` / `DOWN`)
- Interface type (physical or virtual)
- Interface speed

### 2. Monitor Traffic

Displays real-time network traffic information for each interface, including incoming and outgoing packets and bytes.

Users can refresh the displayed information to monitor changes in network activity.

### 3. Show Protocol Statistics

Displays TCP and UDP connection statistics, including sent and received packet information.

### 4. Show IP Addresses

Lists the IP addresses assigned to the available network interfaces.

### 5. Show Bandwidth

Displays real-time bandwidth usage for each network interface, including incoming and outgoing traffic.

**Steps:**

1. Select **Show Bandwidth** from the Monitoring menu.
2. The tool displays bandwidth usage in real time.
3. Press `q` to quit the bandwidth display and stop the monitoring session.

## Initialization of nftables and Open vSwitch

The `initialize()` function prepares nftables and Open vSwitch before their respective management operations are used.

It calls several helper functions:

1. **ensure_nftables:** Checks that the nftables service is running and ready for firewall configuration.
2. **ensure_ovs:** Ensures that Open vSwitch is running and ready for bridge and port management.
3. **ensure_nat_table:** Checks that the NAT table exists.
4. **ensure_filter_chains:** Ensures that the required filter chains are initialized.
5. **ensure_nat_chains:** Ensures that the required NAT chains are initialized.

This initialization prepares the firewall and virtual switching components for the operations performed by the tool.

## Logging and Debugging

The script uses a logging function to record important events and operations.

Log entries include timestamps and information about actions such as:

- Initializing services.
- Applying network configurations.
- Performing management operations.
- Recording relevant errors and events.

The log file is stored at:

```text
/var/log/network_config.log
```

This log can help users review operations and troubleshoot problems.

## Important Warnings

- This tool modifies system network configuration and firewall settings.
- Some operations require administrative privileges.
- Changing IP addresses, DNS settings, routes, or firewall policies can interrupt network connectivity.
- Adding an interface to an OVS bridge clears its existing IPv4 and IPv6 configuration.
- Enabling or configuring networking services can affect other services running on the system.
- Test the tool in a virtual machine or other controlled environment before using it on a production machine.
- Back up existing network and firewall configurations before making changes.

## Project Status

This project provides a menu-driven approach to common Linux network administration tasks. It combines network configuration, firewall management, Open vSwitch operations, and network monitoring in one interactive tool.

## License

MIT. See [LICENSE](LICENSE).