#!/bin/bash

# Ensure the terminal is cleared when the script exits
trap "clear" EXIT

export DIALOGRC=./.dialogrc

# Log file location
LOGFILE="/var/log/network_config.log"

# Log function to record timestamped events
log() {
    echo "$(date '+%Y-%m-%d %H:%M:%S') - $1" | tee -a $LOGFILE 
}

# Function to list all available network interfaces
list_interfaces() {
    ip -o link show | awk -F': ' '{print $2}'
}

# Function to list active connections for a specific network interface
# This is used when modifying network connections
list_connections() {
    local interface=$1
    nmcli -t -f NAME,DEVICE connection show --active | grep ":${interface}" | cut -d: -f1
}

# Function to check if the user canceled an action in dialog interface
# If canceled, return to the main menu
cancel_check() {
    if [[ $? -eq 1 ]]; then
        main_menu
    fi
}

# Function to display error messages in a dialog box, log the error, and exit
error_exit() {
    dialog --msgbox "$1" 6 50
    log "ERROR: $1"
    exit 1
}

# Function to ensure that the nftables service is enabled and running
ensure_nftables() {
    # Check if nftables is enabled
    if ! systemctl is-enabled --quiet nftables; then
        log "Enabling nftables service..."
        systemctl enable nftables
    fi

    # Check if nftables is running
    if ! systemctl is-active --quiet nftables; then
        log "Starting nftables service..."
        systemctl start nftables
    fi

    # Check if nftables service is active, and log only when it starts
    if systemctl is-active --quiet nftables; then
        if ! grep -q "nftables service is running" $LOGFILE; then
            log "nftables service is running."
        fi
    else
        error_exit "Failed to start nftables service. Check your system configuration."
    fi
}


# Function to ensure the 'nat' table exists; create it if not present
ensure_nat_table() {
    if nft list tables | grep -q "nat"; then
        if ! grep -q "nat table already exists" $LOGFILE; then
            log "nat table already exists."
        fi
    else
        nft add table ip nat
        log "Created nat table."
    fi
}

# Function to ensure the default chains in the 'inet filter' table exist; create them if not present
ensure_filter_chains() {
    if ! nft list tables | grep -q "inet filter"; then
        nft add table inet filter
        log "Created inet filter table."
    fi

    # Iterate over input, forward, and output chains, and create them if they don't exist
    for chain in input forward output; do
        if ! nft list chain inet filter $chain &>/dev/null; then
            nft add chain inet filter $chain { type filter hook $chain priority 0 \; }
            log "Chain $chain created."
        fi
    done
}

# Function to ensure NAT chains (prerouting and postrouting) exist; create them if not present
ensure_nat_chains() {
    for chain in prerouting postrouting; do
        if ! nft list chain ip nat $chain &>/dev/null; then
            priority=$( [ "$chain" == "prerouting" ] && echo 0 || echo 100 )
            nft add chain ip nat $chain { type nat hook $chain priority $priority \; }
            log "Chain $chain created."
        fi
    done
}

ensure_ovs() {
    # Check if Open vSwitch is enabled
    if ! systemctl is-enabled --quiet openvswitch-switch; then
        log "Enabling Open vSwitch service..."
        systemctl enable openvswitch-switch
    fi

    # Check if Open vSwitch is running
    if ! systemctl is-active --quiet openvswitch-switch; then
        log "Starting Open vSwitch service..."
        systemctl start openvswitch-switch
    fi

    # Check if Open vSwitch service is active, and log only when it starts
    if systemctl is-active --quiet openvswitch-switch; then
        if ! grep -q "Open vSwitch service is running" $LOGFILE; then
            log "Open vSwitch service is running."
        fi
    else
        error_exit "Failed to start Open vSwitch service. Check your system configuration."
    fi
}


# Function to validate if the provided input is a valid IP address or CIDR block
validate_ip_or_cidr() {
    local input=$1
    local ip_regex='^([0-9]{1,3}\.){3}[0-9]{1,3}$'
    local cidr_regex='^([0-9]{1,3}\.){3}[0-9]{1,3}/[0-9]{1,2}$'

    if [[ $input =~ $ip_regex || $input =~ $cidr_regex ]]; then
        local ip=$(echo $input | cut -d'/' -f1)
        if validate_single_ip "$ip"; then
            return 0
        else
            dialog --msgbox "Invalid IP address: $input" 6 40
            return 1
        fi
    else
        dialog --msgbox "Invalid IP or CIDR: $input" 6 40
        return 1
    fi
}

# Function to validate if a single IP address is within valid ranges
validate_single_ip() {
    local ip=$1
    # Split the IP into an array based on the periods (.)
    IFS='.' read -r -a octets <<< "$ip"
    
    # Check if the number of octets is exactly 4
    if [[ ${#octets[@]} -ne 4 ]]; then
        return 1  # Return error if not 4 octets
    fi

    # Check that each octet is a number between 0 and 255
    for octet in "${octets[@]}"; do
        if ! [[ "$octet" =~ ^[0-9]+$ ]] || ((octet < 0 || octet > 255)); then
            return 1  # Return error if octet is not valid
        fi
    done

    return 0  # Return success if all checks pass
}


# Function to validate if the input is a valid port number (1-65535)
validate_port() {
    local port=$1
    if [[ ! "$port" =~ ^[0-9]{1,5}$ ]] || (( port < 1 || port > 65535 )); then
        dialog --msgbox "Invalid Port: $port. Enter 1-65535." 6 40
        return 1
    fi
    return 0
}

# Function to change DNS settings for a network interface (temporary or permanent)
change_dns() {
    # List available network interfaces
    interfaces=$(list_interfaces)

    # If no interfaces found, log and display a message
    if [[ -z "$interfaces" ]]; then
        log "No network interfaces found."
        dialog --msgbox "No network interfaces found. Please check your network configuration." 6 60
        clear
        return
    fi

    # Display menu to select network interface
    interface=$(dialog --clear --backtitle "Network Configuration" \
                      --title "Select Network Interface for DNS" \
                      --menu "Available Interfaces:" 15 50 4 $(awk '{print NR " " $0}' <<< "$interfaces") 2>&1 >/dev/tty)
    cancel_check

    interface=$(sed -n "${interface}p" <<< "$interfaces")

    # Check if the interface is part of any OVS bridge
    if ovs-vsctl list-ports $(ovs-vsctl list-br) | grep -q "$interface"; then
        log "DNS cannot be set on OVS interface '$interface'."
        dialog --msgbox "DNS cannot be set on an interface linked to Open vSwitch (OVS)." 6 50
        return
    fi

    # Prompt user to enter new DNS server
    dns=$(dialog --inputbox "Enter the new DNS server IP:" 8 40 2>&1 >/dev/tty)
    cancel_check

    # If no DNS entered, log and display a message
    if [[ -z "$dns" ]]; then
        dialog --msgbox "You did not enter any DNS. Please provide a valid DNS address." 6 60
        log "No DNS entered for $interface."
        return
    fi

    # Validate the DNS format (must be an IP address)
    if ! validate_single_ip "$dns"; then
        log "Invalid DNS format entered: $dns"
        dialog --msgbox "Invalid DNS format." 6 40
        return
    fi

    # Temporarily apply the new DNS to the interface
    if ! nmcli device modify "$interface" ipv4.dns "$dns"; then
        log "Failed to change DNS for $interface."
        dialog --msgbox "Failed to change DNS for interface '$interface'. Check logs." 6 50
        return
    fi

    # Ask if the DNS change should be made permanent
    dialog --yesno "Do you want to make this DNS change permanent?" 6 40
    cancel_check

    response=$?
    if [ $response -eq 0 ]; then
        # Get active connection for the selected interface
        connection_names=$(list_connections "$interface")
        IFS=$'\n' read -r -a connections <<< "$connection_names"

        # Check if any active connections were found
        if [[ ${#connections[@]} -eq 0 ]]; then
            dialog --msgbox "Error: No active connections found for interface '$interface'." 6 50
            log "No active connections found for $interface."
            clear
            return
        fi

        # Modify the connection to permanently apply the DNS change
        if [[ ${#connections[@]} -eq 1 ]]; then
            connection_name="${connections[0]}"
        else
            # Let the user choose from multiple connections
            connection_name=$(dialog --menu "Select Connection" 15 50 10 $(awk '{print NR " " $0}' <<< "$connection_names") 2>&1 >/dev/tty)
            connection_name=$(sed -n "${connection_name}p" <<< "$connection_names")
        fi

        if ! nmcli connection modify "$connection_name" ipv4.dns "$dns"; then
            log "Failed to make DNS permanent for $connection_name."
            dialog --msgbox "Failed to make DNS permanent. Check logs." 6 50
            return
        fi
        # Restart the connection to apply the change
        nmcli connection down "$connection_name" && nmcli connection up "$connection_name"
        log "DNS change made permanent for connection '$connection_name'."
        dialog --msgbox "DNS updated permanently for connection '$connection_name'." 6 50
    else
        log "DNS change was not made permanent for $interface."
        dialog --msgbox "DNS change was not made permanent." 6 40
    fi

    clear
}

# Function to change the hostname of the system
change_hostname() {
    # Prompt user to enter new hostname
    hostname=$(dialog --inputbox "Enter new hostname:" 8 40 2>&1 >/dev/tty)
    cancel_check

    # Validate hostname entry
    if [[ -z "$hostname" ]]; then
        log "No hostname entered."
        dialog --msgbox "No hostname entered." 6 40
        return
    elif [[ "$hostname" =~ ^- || "$hostname" =~ -$ || ! "$hostname" =~ ^[a-zA-Z0-9.-]+$ || ${#hostname} -gt 253 ]]; then
        log "Invalid hostname entered: $hostname"
        dialog --msgbox "Invalid hostname. Hostname must only contain alphanumeric characters, hyphens, and periods." 6 60
        return
    fi

    # Apply the new hostname
    if hostnamectl set-hostname "$hostname"; then
        log "Hostname changed to $hostname."
        dialog --msgbox "Hostname changed to '$hostname'." 6 40
    else
        log "Failed to change hostname to $hostname."
        dialog --msgbox "Failed to change hostname. Check logs." 6 40
    fi
    clear
}

# Function to set a static IP address for a network interface (temporary or permanent)
set_static_ip() {
    # List available network interfaces
    available_interfaces=$(list_interfaces)

    # If no interfaces found, log and display a message
    if [[ -z "$available_interfaces" ]]; then
        log "No network interfaces found for static IP."
        dialog --msgbox "No network interfaces found. Please check your network configuration." 6 60
        clear
        return
    fi

    # Display menu to select network interface
    selected_interface=$(dialog --clear --backtitle "Network Configuration" \
                                --title "Select Network Interface for Static IP" \
                                --menu "Available Interfaces:" 15 50 4 $(awk '{print NR " " $0}' <<< "$available_interfaces") 2>&1 >/dev/tty)
    cancel_check

    selected_interface=$(sed -n "${selected_interface}p" <<< "$available_interfaces")

    # Check if the interface is part of any OVS bridge
    if ovs-vsctl list-ports $(ovs-vsctl list-br) | grep -q "$selected_interface"; then
        log "Static IP cannot be set on OVS interface '$selected_interface'."
        dialog --msgbox "Static IP cannot be set on an interface linked to Open vSwitch (OVS)." 6 50
        return
    fi

    # Prompt user to enter the static IP address
    ip_address=$(dialog --inputbox "Enter static IP address:" 8 40 2>&1 >/dev/tty)
    cancel_check

    # Validate IP address format
    if ! validate_single_ip "$ip_address"; then
        log "Invalid IP address format: $ip_address"
        dialog --msgbox "Invalid IP address format." 6 40
        return
    fi

    # Prompt user to enter the subnet mask in CIDR notation
    subnet_mask=$(dialog --inputbox "Enter subnet mask (CIDR notation, e.g., /24):" 8 40 2>&1 >/dev/tty)
    cancel_check

    # Validate subnet mask format
    if [[ ! "$subnet_mask" =~ ^/[0-9]{1,2}$ ]] || (( ${subnet_mask#/} < 0 || ${subnet_mask#/} > 32 )); then
        log "Invalid subnet mask format: $subnet_mask"
        dialog --msgbox "Invalid subnet mask format. The correct format is /n, where n is between 0 and 32." 6 40
        return
    fi

    # Apply the static IP address temporarily
    if nmcli device modify "$selected_interface" ipv4.addresses "$ip_address$subnet_mask"; then
        nmcli device modify "$selected_interface" ipv4.method manual
        log "Set static IP $ip_address$subnet_mask on $selected_interface temporarily."
        dialog --msgbox "Static IP address updated temporarily for interface '$selected_interface'." 6 40
    else
        log "Failed to set static IP on $selected_interface."
        dialog --msgbox "Failed to set static IP on $selected_interface. Check logs." 6 50
        return
    fi

    # Ask if the static IP should be made permanent
    dialog --yesno "Do you want to make this static IP change permanent?" 6 40
    cancel_check

    connection_names=$(list_connections "$selected_interface")
    IFS=$'\n' read -r -a connections <<< "$connection_names"

    # Check if any active connections were found
    if [[ ${#connections[@]} -eq 0 ]]; then
        log "No active connections found for $selected_interface."
        dialog --msgbox "No active connections found for interface '$selected_interface'." 6 50
        clear
        return
    fi

    # Modify the connection to apply the static IP permanently
    if [[ ${#connections[@]} -eq 1 ]]; then
        connection_name="${connections[0]}"
    else
        # Let the user choose from multiple connections
        connection_name=$(dialog --menu "Select Connection" 15 50 10 $(awk '{print NR " " $0}' <<< "$connection_names") 2>&1 >/dev/tty)
        connection_name=$(sed -n "${connection_name}p" <<< "$connection_names")
    fi

    if nmcli connection modify "$connection_name" ipv4.addresses "$ip_address$subnet_mask"; then
        nmcli connection down "$connection_name" && nmcli connection up "$connection_name"
        log "Permanent static IP $ip_address$subnet_mask set on connection '$connection_name'."
        dialog --msgbox "Static IP address updated permanently for connection '$connection_name'." 6 50
    else
        log "Failed to make static IP permanent for $connection_name."
        dialog --msgbox "Failed to make static IP permanent. Check logs." 6 50
    fi
    clear
}

# Function to enable DHCP for a network interface (temporary or permanent)
enable_dhcp() {
    # List available network interfaces
    interfaces=$(list_interfaces)

    # If no interfaces found, log and display a message
    if [[ -z "$interfaces" ]]; then
        log "No network interfaces found for DHCP."
        dialog --msgbox "No network interfaces found. Please check your network configuration." 6 60
        clear
        return
    fi

    # Display menu to select network interface
    interface=$(dialog --clear --backtitle "Network Configuration" \
                      --title "Select Network Interface for DHCP" \
                      --menu "Available Interfaces:" 15 50 4 $(awk '{print NR " " $0}' <<< "$interfaces") 2>&1 >/dev/tty)
    cancel_check

    interface=$(sed -n "${interface}p" <<< "$interfaces")

    # Check if the interface is part of any OVS bridge
    if ovs-vsctl list-ports $(ovs-vsctl list-br) | grep -q "$interface"; then
        log "DHCP cannot be enabled on OVS interface '$interface'."
        dialog --msgbox "DHCP cannot be enabled on an interface linked to Open vSwitch (OVS)." 6 50
        return
    fi

    # Temporarily enable DHCP for the selected interface
    if nmcli device modify "$interface" ipv4.method auto; then
        log "DHCP enabled on $interface temporarily."
        dialog --msgbox "DHCP enabled temporarily on interface '$interface'." 6 40
    else
        log "Failed to enable DHCP on $interface."
        dialog --msgbox "Failed to enable DHCP. Check logs." 6 50
        return
    fi

    # Ask if the DHCP change should be made permanent
    dialog --yesno "Do you want to make this DHCP change permanent?" 6 40
    cancel_check

    connection_names=$(list_connections "$interface")
    IFS=$'\n' read -r -a connections <<< "$connection_names"

    # Check if any active connections were found
    if [[ ${#connections[@]} -eq 0 ]]; then
        log "No active connections found for $interface."
        dialog --msgbox "No active connections found for interface '$interface'." 6 50
        clear
        return
    fi

    # Modify the connection to apply the DHCP setting permanently
    if [[ ${#connections[@]} -eq 1 ]]; then
        connection_name="${connections[0]}"
    else
        # Let the user choose from multiple connections
        connection_name=$(dialog --menu "Select Connection" 15 50 10 $(awk '{print NR " " $0}' <<< "$connection_names") 2>&1 >/dev/tty)
        connection_name=$(sed -n "${connection_name}p" <<< "$connection_names")
    fi

    if nmcli connection modify "$connection_name" ipv4.method auto; then
        nmcli connection down "$connection_name" && nmcli connection up "$connection_name"
        log "DHCP permanently enabled on connection '$connection_name'."
        dialog --msgbox "DHCP enabled permanently for connection '$connection_name'." 6 50
    else
        log "Failed to make DHCP permanent for $connection_name."
        dialog --msgbox "Failed to make DHCP permanent. Check logs." 6 50
    fi
    clear
}

# Function to add or delete network routes (temporary or permanent)
add_delete_routes() {
    # Prompt user to choose between adding or deleting a route
    action=$(dialog --menu "Choose an action:" 15 40 2 \
                    1 "Add Route" \
                    2 "Delete Route" 3>&1 1>&2 2>&3)
    cancel_check

    case $action in
        1)  
        # Add a route
            interfaces=$(list_interfaces)
            interface=$(dialog --clear --backtitle "Network Configuration" \
                              --title "Select Network Interface" \
                              --menu "Available Interfaces:" 15 50 4 $(awk '{print NR " " $0}' <<< "$interfaces") 2>&1 >/dev/tty)
            cancel_check

            interface=$(sed -n "${interface}p" <<< "$interfaces")

            destination=$(dialog --inputbox "Enter the destination network (e.g., 192.168.1.0/24):" 8 40 2>&1 >/dev/tty)
            cancel_check

            
            # Validate destination network format using validate_ip_or_cidr
            if ! validate_ip_or_cidr "$destination"; then
                return
            fi

            gateway=$(dialog --inputbox "Enter the gateway IP address:" 8 40 2>&1 >/dev/tty)
            cancel_check


            # Validate gateway IP address using validate_single_ip
            if ! validate_single_ip "$gateway"; then
                dialog --msgbox "Invalid gateway IP address format." 6 50
                return
            fi

            # Add the route temporarily
            if [[ -n "$destination" && -n "$gateway" ]]; then
                output=$(ip route add "$destination" via "$gateway" dev "$interface" 2>&1)
                status=$?

                if [ $status -ne 0 ]; then
                    log "Failed to add route: $output"
                    dialog --msgbox "Failed to add route: $output" 8 50
                    return
                fi

                log "Added route to $destination via $gateway on $interface."

                # Ask if the route should be added permanently
                dialog --yesno "Do you want to add this route permanently?" 6 50
                cancel_check

                connection_names=$(list_connections "$interface")
                IFS=$'\n' read -r -a connections <<< "$connection_names"

                # Check if any active connections were found
                if [[ ${#connections[@]} -eq 0 ]]; then
                    log "No active connections found for $interface."
                    dialog --msgbox "Error: No active connections found for interface '$interface'." 6 50
                    clear
                    return
                fi

                # Apply the route permanently by modifying the connection
                if [[ ${#connections[@]} -eq 1 ]]; then
                    connection_name="${connections[0]}"
                else
                    # Let the user choose from multiple connections
                    connection_name=$(dialog --menu "Select Connection" 15 50 10 $(awk '{print NR " " $0}' <<< "$connection_names") 2>&1 >/dev/tty)
                    connection_name=$(sed -n "${connection_name}p" <<< "$connection_names")
                fi

                if nmcli connection modify "$connection_name" +ipv4.routes "$destination $gateway"; then
                    nmcli connection down "$connection_name"
                    nmcli connection up "$connection_name"
                    log "Permanent route to $destination via $gateway added on connection '$connection_name'."
                    dialog --msgbox "Permanent route to '$destination' via '$gateway' added on connection '$connection_name'." 6 50
                else
                    log "Failed to add permanent route for $connection_name."
                    dialog --msgbox "Failed to add permanent route. Check logs." 6 50
                fi
            fi
            ;;
        2)  
        # Delete a route
            routes=$(ip route show)
            if [ -z "$routes" ]; then
                dialog --msgbox "No routes found. Returning to main menu." 6 40
                log "No routes found to delete."
                clear
                return
            fi

            # Display a list of routes for the user to select which to delete
            route_options=()
            IFS=$'\n' read -r -d '' -a routes_array <<< "$routes"
            for i in "${!routes_array[@]}"; do
                route_options+=("$i" "${routes_array[$i]}")
            done

            route_selection=$(dialog --clear --backtitle "Network Configuration" \
                                    --title "Select Route to Delete" \
                                    --menu "Existing Routes:" 15 50 20 \
                                    "${route_options[@]}" 2>&1 >/dev/tty)
            cancel_check

            selected_route="${routes_array[$route_selection]}"
            selected_destination=$(echo "$selected_route" | awk '{print $1}')
            selected_gateway=$(echo "$selected_route" | awk '{print $3}')
            interface=$(echo "$selected_route" | awk '{print $5}')

            # Ask if the user wants to delete the route permanently
            dialog --yesno "Do you want to delete this route permanently?" 6 50
            cancel_check

            connection_name=$(nmcli -t -f NAME,DEVICE connection show --active | grep ":${interface}" | cut -d: -f1)
            if [[ -z "$connection_name" ]]; then
                log "No active connection found for interface $interface when deleting route $selected_destination."
                dialog --msgbox "No active connection found for interface '$interface'." 6 50
                clear
                return
            fi

            # Delete the route permanently from the connection
            nmcli connection modify "$connection_name" -ipv4.routes "$selected_destination $selected_gateway"
            nmcli connection down "$connection_name"
            nmcli connection up "$connection_name"
            log "Permanent route '$selected_route' deleted from connection '$connection_name'."
            dialog --msgbox "Permanent route '$selected_route' deleted from connection '$connection_name'." 6 50
            clear
            ;;
    esac
}

# Function to display a menu to select a chain (with options for NAT chains if needed)
select_chain() {
    local chains=("1" "input" "2" "output" "3" "forward")
    [[ "$1" == "yes" ]] && chains+=("4" "prerouting" "5" "postrouting")

    local choice=$(dialog --menu "Select Chain:" 15 50 ${#chains[@]} "${chains[@]}" 3>&1 1>&2 2>&3)
    echo "${chains[$((choice * 2 - 1))]}"
}

# Function to display a menu to select an action (with an option for 'reject' if needed)
select_action() {
    local actions=("1" "accept" "2" "drop")
    [[ "$1" == "yes" ]] && actions+=("3" "reject")

    local choice=$(dialog --menu "Select Action:" 15 50 ${#actions[@]} "${actions[@]}" 3>&1 1>&2 2>&3)
    echo "${actions[$((choice * 2 - 1))]}"
}

# Function to confirm and execute the generated nftables command
confirm_and_execute() {
    local command="$1"
    dialog --msgbox "Generated Command:\n\n$command" 15 50
    dialog --yesno "Execute this command?" 7 50
    if [ $? -eq 0 ]; then
        if sudo bash -c "$command"; then
            log "Executed: $command"

            # Save the ruleset to the configuration file after each successful command
            sudo nft list ruleset > /etc/nftables.conf
            log "Saved ruleset to /etc/nftables.conf"
        else
            log "Failed: $command"
        fi
    else
        log "Command execution cancelled."
    fi
}

# Functions to configure specific types of nftables rules
# Example: Connection tracking state rule
configure_ct_state_rule() {
    local state=$(dialog --menu "Select State:" 15 50 4 \
        1 "established" 2 "related" 3 "invalid" 4 "new" 3>&1 1>&2 2>&3)
    state=$(case $state in 1) echo "established" ;; 2) echo "related" ;; 3) echo "invalid" ;; 4) echo "new" ;; esac)
    local action=$(select_action "yes")
    local chain=$(select_chain "no")

    confirm_and_execute "nft add rule inet filter $chain ct state $state $action"
}

# Example: ICMP rule configuration
configure_icmp_rule() {
    local source_ip=$(dialog --inputbox "Enter Source IP or CIDR:" 8 50 3>&1 1>&2 2>&3)
    if ! validate_ip_or_cidr "$source_ip"; then return; fi

    local dest_ip=$(dialog --inputbox "Enter Destination IP or CIDR:" 8 50 3>&1 1>&2 2>&3)
    if ! validate_ip_or_cidr "$dest_ip"; then return; fi

    local icmp_type=$(dialog --menu "Select ICMP Type:" 15 50 2 \
        1 "echo-request" 2 "destination-unreachable" 3>&1 1>&2 2>&3)
    icmp_type=$( [ "$icmp_type" == "1" ] && echo "echo-request" || echo "destination-unreachable" )

    local action=$(select_action "no")
    local chain=$(select_chain "no")

    confirm_and_execute "nft add rule inet filter $chain ip saddr $source_ip ip daddr $dest_ip icmp type $icmp_type $action"
}

# Example: IP rule configuration (with protocol and port selection)
configure_ip_rule() {
    local source_ip=$(dialog --inputbox "Enter Source IP or CIDR:" 8 50 3>&1 1>&2 2>&3)
    if ! validate_ip_or_cidr "$source_ip"; then return; fi

    local dest_ip=$(dialog --inputbox "Enter Destination IP or CIDR:" 8 50 3>&1 1>&2 2>&3)
    if ! validate_ip_or_cidr "$dest_ip"; then return; fi

    local protocol=$(dialog --menu "Select Protocol:" 15 50 2 1 "tcp" 2 "udp" 3>&1 1>&2 2>&3)
    protocol=$( [ "$protocol" == "1" ] && echo "tcp" || echo "udp" )

    local dest_port=$(dialog --inputbox "Enter Destination Port:" 8 50 3>&1 1>&2 2>&3)
    if ! validate_port "$dest_port"; then return; fi

    local action=$(select_action "yes")
    local chain=$(select_chain "no")

    confirm_and_execute "nft add rule inet filter $chain ip saddr $source_ip ip daddr $dest_ip $protocol dport $dest_port $action"
}

# Example: Masquerade rule configuration (used for source NAT)
configure_masquerade_rule() {
    local source_ip=$(dialog --inputbox "Enter Source IP or CIDR:" 8 50 3>&1 1>&2 2>&3)
    if ! validate_ip_or_cidr "$source_ip"; then return; fi

    confirm_and_execute "nft add rule ip nat postrouting ip saddr $source_ip masquerade"
}

# Example: DNAT rule configuration (used for destination NAT)
configure_dnat_rule() {
    local source_ip=$(dialog --inputbox "Enter Source IP or CIDR:" 8 50 3>&1 1>&2 2>&3)
    if ! validate_ip_or_cidr "$source_ip"; then return; fi

    local dest_ip=$(dialog --inputbox "Enter Destination IP:" 8 50 3>&1 1>&2 2>&3)
    if ! validate_ip_or_cidr "$dest_ip"; then return; fi

    local dest_port=$(dialog --inputbox "Enter Destination Port:" 8 50 3>&1 1>&2 2>&3)
    if ! validate_port "$dest_port"; then return; fi

    local new_ip=$(dialog --inputbox "Enter New IP:" 8 50 3>&1 1>&2 2>&3)
    if ! validate_ip_or_cidr "$new_ip"; then return; fi

    local new_port=$(dialog --inputbox "Enter New Port:" 8 50 3>&1 1>&2 2>&3)
    if ! validate_port "$new_port"; then return; fi

    confirm_and_execute "nft add rule ip nat prerouting ip saddr $source_ip ip daddr $dest_ip tcp dport $dest_port dnat to $new_ip:$new_port"
}

# Function to add a custom rule; displays an input box for manual rule input
configure_custom_rule() {
    local chain=$(select_chain "yes")
    local custom_rule=$(dialog --inputbox "Enter Custom Rule:" 15 70 3>&1 1>&2 2>&3)

    # Check if the custom rule input is empty
    if [[ -z "$custom_rule" ]]; then
        dialog --msgbox "Custom rule cannot be empty." 6 40
        log "Custom rule input was empty."
        return 1
    fi

    # Determine the appropriate table based on the chain
    local table=$( [[ "$chain" == "prerouting" || "$chain" == "postrouting" ]] && echo "ip nat" || echo "inet filter" )

    # Try to execute the rule and capture any errors
    local command="nft add rule $table $chain $custom_rule"
    if ! sudo bash -c "$command"; then
        dialog --msgbox "Failed to add custom rule. Check your syntax." 6 50
        log "Failed to execute custom rule: $command"
        return 1
    fi

    log "Successfully added custom rule: $command"
    dialog --msgbox "Custom rule added successfully." 6 40
}

# Function to set default policy for a chain (e.g., accept/drop/reject by default)
set_default_chain_policy() {
    local chain=$(select_chain "yes")  # Allow selection of pre/postrouting chains
    local action=$(select_action "no")

    # Determine the correct table (nat or filter) based on the selected chain
    local table
    if [[ "$chain" == "prerouting" || "$chain" == "postrouting" ]]; then
        table="ip nat"
    else
        table="inet filter"
    fi

    confirm_and_execute "nft chain $table $chain { policy $action \; }"
}

# Function to display the current nftables ruleset
list_rules() {
    local rules=$(nft list ruleset | less)
    dialog --msgbox "$rules" 25 80
    log "Displayed list of rules."
}

add_bridge() {
    # Prompt user for the bridge name
    bridge_name=$(dialog --inputbox "Enter the name for the new OVS Bridge:" 8 40 3>&1 1>&2 2>&3)

    # Check if the bridge name is provided
    if [ -z "$bridge_name" ]; then
        dialog --msgbox "Bridge name cannot be empty." 6 40
        return
    fi

    # Add the OVS bridge using ovs-vsctl
    if ovs-vsctl add-br "$bridge_name"; then
        log "Added OVS bridge: $bridge_name"
        dialog --msgbox "Bridge '$bridge_name' added successfully." 6 40
    else
        log "Failed to add OVS bridge: $bridge_name"
        dialog --msgbox "Failed to add bridge. Please check logs for more details." 6 40
    fi
}

remove_bridge() {
    # Prompt user for the bridge name to remove
    bridge_name=$(dialog --inputbox "Enter the name of the OVS Bridge to remove:" 8 40 3>&1 1>&2 2>&3)

    # Check if the bridge name is provided
    if [ -z "$bridge_name" ]; then
        dialog --msgbox "Bridge name cannot be empty." 6 40
        return
    fi

    # Remove the OVS bridge using ovs-vsctl
    if ovs-vsctl del-br "$bridge_name"; then
        log "Removed OVS bridge: $bridge_name"
        dialog --msgbox "Bridge '$bridge_name' removed successfully." 6 40
    else
        log "Failed to remove OVS bridge: $bridge_name"
        dialog --msgbox "Failed to remove bridge. Please check logs for more details." 6 40
    fi
}

add_port_to_bridge() {
    # Get the list of existing bridges
    bridges=$(ovs-vsctl list-br)
    
    # If no bridges exist, display a message
    if [ -z "$bridges" ]; then
        dialog --msgbox "No OVS bridges found." 6 40
        log "No OVS bridges to add a port to."
        return
    fi
    
    # Let the user select a bridge
    bridge_name=$(dialog --menu "Select OVS Bridge to add a port" 15 50 10 $(awk '{print NR " " $0}' <<< "$bridges") 2>&1 >/dev/tty)
    bridge_name=$(sed -n "${bridge_name}p" <<< "$bridges")

    # Get the list of interfaces
    interfaces=$(list_interfaces)

    # Let the user select an interface to add to the bridge
    interface_name=$(dialog --menu "Select interface to add" 15 50 10 $(awk '{print NR " " $0}' <<< "$interfaces") 2>&1 >/dev/tty)
    interface_name=$(sed -n "${interface_name}p" <<< "$interfaces")

    # Get the active connection name for the interface using nmcli
    connection_name=$(nmcli -t -f NAME,DEVICE connection show --active | grep ":${interface_name}" | cut -d: -f1)


    # Permanently remove all IPv4 addresses from the interface's configuration
    if [[ -n "$connection_name" ]]; then
        nmcli connection modify "$connection_name" ipv4.addresses ""
        nmcli connection modify "$connection_name" ipv4.dns ""
        nmcli connection modify "$connection_name" ipv4.method "disabled"
        nmcli connection modify "$connection_name" ipv6.addresses ""
        nmcli connection modify "$connection_name" ipv6.dns ""
        nmcli connection modify "$connection_name" ipv6.method "disabled"
        nmcli connection down "$connection_name"
        nmcli connection up "$connection_name"
        log "Permanently removed all IPv4 addresses from connection '$connection_name' for interface '$interface_name'."
    else
        log "No active connection found for interface '$interface_name'."
    fi

    # Add the selected interface to the selected bridge
    if ovs-vsctl add-port "$bridge_name" "$interface_name"; then
        log "Added interface '$interface_name' to bridge '$bridge_name'."
        dialog --msgbox "Interface '$interface_name' added to bridge '$bridge_name'." 6 40
    else
        log "Failed to add interface '$interface_name' to bridge '$bridge_name'."
        dialog --msgbox "Failed to add interface to bridge. Check logs." 6 40
    fi
}


remove_port_from_bridge() {
    # Get the list of existing bridges
    bridges=$(ovs-vsctl list-br)
    
    # If no bridges exist, display a message
    if [ -z "$bridges" ]; then
        dialog --msgbox "No OVS bridges found." 6 40
        log "No OVS bridges to remove a port from."
        return
    fi

    # Let the user select a bridge
    bridge_name=$(dialog --menu "Select OVS Bridge to remove a port" 15 50 10 $(awk '{print NR " " $0}' <<< "$bridges") 2>&1 >/dev/tty)
    bridge_name=$(sed -n "${bridge_name}p" <<< "$bridges")

    # Get the list of ports on the selected bridge
    ports=$(ovs-vsctl list-ports "$bridge_name")

    # If no ports exist on the bridge, display a message
    if [ -z "$ports" ]; then
        dialog --msgbox "No ports found on bridge '$bridge_name'." 6 40
        log "No ports to remove from bridge '$bridge_name'."
        return
    fi

    # Let the user select a port to remove
    port_name=$(dialog --menu "Select port to remove" 15 50 10 $(awk '{print NR " " $0}' <<< "$ports") 2>&1 >/dev/tty)
    port_name=$(sed -n "${port_name}p" <<< "$ports")

    # Remove the selected port from the selected bridge
    if ovs-vsctl del-port "$bridge_name" "$port_name"; then
        log "Removed port '$port_name' from bridge '$bridge_name'."
        dialog --msgbox "Port '$port_name' removed from bridge '$bridge_name'." 6 40
    else
        log "Failed to remove port '$port_name' from bridge '$bridge_name'."
        dialog --msgbox "Failed to remove port from bridge. Check logs." 6 40
    fi
}

# Function to toggle the state of a port on an OVS bridge (on or off)
toggle_port_state() {
    local state=$1  # 'up' for on, 'down' for off

    # Get the list of existing bridges
    bridges=$(ovs-vsctl list-br)
    
    # If no bridges exist, display a message
    if [ -z "$bridges" ]; then
        dialog --msgbox "No OVS bridges found." 6 40
        log "No OVS bridges to toggle port state."
        return
    fi
    
    # Let the user select a bridge
    bridge_name=$(dialog --menu "Select OVS Bridge" 15 50 10 $(awk '{print NR " " $0}' <<< "$bridges") 2>&1 >/dev/tty)
    bridge_name=$(sed -n "${bridge_name}p" <<< "$bridges")

    # Get the list of ports on the selected bridge
    ports=$(ovs-vsctl list-ports "$bridge_name")

    # If no ports exist on the bridge, display a message
    if [ -z "$ports" ]; then
        dialog --msgbox "No ports found on bridge '$bridge_name'." 6 40
        log "No ports to toggle on bridge '$bridge_name'."
        return
    fi

    # Let the user select a port
    port_name=$(dialog --menu "Select port" 15 50 10 $(awk '{print NR " " $0}' <<< "$ports") 2>&1 >/dev/tty)
    port_name=$(sed -n "${port_name}p" <<< "$ports")

    # Toggle the port state using the ifconfig or ip command
    if [ "$state" = "up" ]; then
        if ip link set "$port_name" up; then
            log "Set port '$port_name' on bridge '$bridge_name' to state 'up'."
            dialog --msgbox "Port '$port_name' on bridge '$bridge_name' is now up." 6 40
        else
            log "Failed to set port '$port_name' on bridge '$bridge_name' to state 'up'."
            dialog --msgbox "Failed to change port state. Check logs." 6 40
        fi
    elif [ "$state" = "down" ]; then
        if ip link set "$port_name" down; then
            log "Set port '$port_name' on bridge '$bridge_name' to state 'down'."
            dialog --msgbox "Port '$port_name' on bridge '$bridge_name' is now down." 6 40
        else
            log "Failed to set port '$port_name' on bridge '$bridge_name' to state 'down'."
            dialog --msgbox "Failed to change port state. Check logs." 6 40
        fi
    fi
}

# Configure port as Trunk or Access 
configure_port_mode() {
    # List available network interfaces
    interfaces=$(list_interfaces)

    # If no interfaces found, log and display a message
    if [[ -z "$interfaces" ]]; then
        log "No network interfaces found."
        dialog --msgbox "No network interfaces found. Please check your network configuration." 6 60
        clear
        return
    fi

    # Display menu to select network interface
    interface=$(dialog --clear --backtitle "Port Configuration" \
                      --title "Select Network Interface for Port Mode Configuration" \
                      --menu "Available Interfaces:" 15 50 4 $(awk '{print NR " " $0}' <<< "$interfaces") 2>&1 >/dev/tty)
    cancel_check

    interface=$(sed -n "${interface}p" <<< "$interfaces")

    # Check current port mode (Trunk or Access)
    current_mode=$(ovs-vsctl list port "$interface" | grep vlan_mode | awk '{print $3}')

    if [[ "$current_mode" == "trunk" ]]; then
        dialog --msgbox "$interface is currently in Trunk mode." 6 40
    elif [[ "$current_mode" == "access" ]]; then
        dialog --msgbox "$interface is currently in Access mode." 6 40
    else
        dialog --msgbox "Unable to determine current port mode." 6 40
    fi

    # Select mode (Trunk or Access)
    port_mode=$(dialog --clear --backtitle "Port Mode Configuration" \
                      --title "Select Port Mode" \
                      --menu "Available Modes:" 15 50 2 \
                      1 "Trunk" \
                      2 "Access" 2>&1 >/dev/tty)
    cancel_check

    case $port_mode in
        1) 
            log "Configuring $interface as Trunk."
            # Clear the access tag to ensure it's in trunk mode only
            ovs-vsctl clear port "$interface" tag

            # Prompt for VLANs to allow in trunk mode
            vlans=$(dialog --inputbox "Enter VLAN IDs to allow (e.g., 10,20,30 or 1-100):" 8 40 2>&1 >/dev/tty)
            cancel_check

            # Configure the port with specified VLANs
            ovs-vsctl set port "$interface" trunks=$vlans vlan_mode=trunk
            if [[ $? -eq 0 ]]; then
                log "$interface configured as Trunk for VLANs $vlans."
                dialog --msgbox "$interface successfully configured as Trunk for VLANs $vlans." 6 40
            else
                log "Failed to configure $interface as Trunk."
                dialog --msgbox "Failed to configure $interface as Trunk. Check logs." 6 50
            fi
            ;;
        2)
            log "Configuring $interface as Access."
            # Clear the trunk setting to ensure it's in access mode only
            ovs-vsctl clear port "$interface" trunks

            vlan_id=$(dialog --inputbox "Enter VLAN ID for Access (1-4094):" 8 40 2>&1 >/dev/tty)
            cancel_check

            # Validate the VLAN ID
            if [[ "$vlan_id" =~ ^[0-9]+$ ]] && [ "$vlan_id" -ge 1 ] && [ "$vlan_id" -le 4094 ]; then
                # Set the port as Access with the specified VLAN ID
                ovs-vsctl set port "$interface" tag=$vlan_id vlan_mode=access
                if [[ $? -eq 0 ]]; then
                    log "$interface configured as Access with VLAN $vlan_id."
                    dialog --msgbox "$interface successfully configured as Access with VLAN $vlan_id." 6 40
                else
                    log "Failed to configure $interface as Access."
                    dialog --msgbox "Failed to configure $interface as Access. Check logs." 6 50
                fi
            else
                log "Invalid VLAN ID: $vlan_id"
                dialog --msgbox "Invalid VLAN ID. Please enter a value between 1 and 4094." 6 40
                configure_port_mode  # Retry the function in case of invalid input
            fi
            ;;
    esac
    clear
}

# Create interface VLAN
create_vlan_interface() {
    # Get the list of existing bridges
    bridges=$(ovs-vsctl list-br)
    
    # Check if any bridges exist
    if [ -z "$bridges" ]; then
        dialog --msgbox "No Open vSwitch bridges found." 6 40
        log "No OVS bridges found."
        return 1
    fi

    # Let the user select a bridge (switch)
    switch_name=$(dialog --menu "Select Open vSwitch Bridge" 15 50 10 $(awk '{print NR " " $0}' <<< "$bridges") 2>&1 >/dev/tty)
    cancel_check
    switch_name=$(sed -n "${switch_name}p" <<< "$bridges")
    
    # Error handling: Check if a valid bridge was selected
    if [ -z "$switch_name" ]; then
        dialog --msgbox "No bridge selected. Please select a valid Open vSwitch bridge." 6 40
        log "Failed to select a valid Open vSwitch bridge."
        return 1
    fi

    # Prompt user for interface VLAN name
    vlan_iface=$(dialog --inputbox "Enter the name of the interface VLAN:" 8 40 3>&1 1>&2 2>&3)
    cancel_check
    # Error handling: Check if VLAN interface name is provided
    if [ -z "$vlan_iface" ]; then
        dialog --msgbox "Interface VLAN name cannot be empty." 6 40
        log "VLAN interface name not provided."
        return 1
    fi

    # Prompt user for VLAN number
    vlan_num=$(dialog --inputbox "Enter the VLAN number (1-4094):" 8 40 3>&1 1>&2 2>&3)
    cancel_check
    # Error handling: Validate the VLAN number
    if [[ ! "$vlan_num" =~ ^[0-9]+$ ]] || [ "$vlan_num" -lt 1 ] || [ "$vlan_num" -gt 4094 ]; then
        dialog --msgbox "Invalid VLAN number. Please enter a value between 1 and 4094." 6 40
        log "Invalid VLAN number: $vlan_num"
        return 1
    fi

    # Create VLAN interface
    log "Creating VLAN interface $vlan_iface on switch $switch_name with VLAN tag $vlan_num."
    if ovs-vsctl add-port "$switch_name" "$vlan_iface" tag="$vlan_num"; then
        log "VLAN interface $vlan_iface added to switch $switch_name with tag $vlan_num."
    else
        dialog --msgbox "Failed to add VLAN interface. Check logs for details." 6 40
        log "Failed to add VLAN interface $vlan_iface to switch $switch_name."
        return 1
    fi

    # Set the VLAN interface as internal
    if ovs-vsctl set interface "$vlan_iface" type=internal; then
        log "Set interface $vlan_iface as internal."
    else
        dialog --msgbox "Failed to set interface type to internal for $vlan_iface. Check logs." 6 40
        log "Failed to set interface $vlan_iface as internal."
        return 1
    fi

    # Bring the VLAN interface up
    if ip link set dev "$vlan_iface" up; then
        log "VLAN interface $vlan_iface brought up."
    else
        dialog --msgbox "Failed to bring up VLAN interface $vlan_iface. Check logs." 6 40
        log "Failed to bring up VLAN interface $vlan_iface."
        return 1
    fi

    # Bring the switch interface up
    if ip link set dev "$switch_name" up; then
        log "Switch interface $switch_name brought up."
    else
        dialog --msgbox "Failed to bring up switch interface $switch_name. Check logs." 6 40
        log "Failed to bring up switch interface $switch_name."
        return 1
    fi

    dialog --msgbox "VLAN interface $vlan_iface created and activated successfully on switch $switch_name with VLAN $vlan_num." 6 40
    log "VLAN interface $vlan_iface on switch $switch_name is up with VLAN $vlan_num."
}

# Function to set IP on a VLAN interface
set_ip_on_vlan() {
    # Get the list of existing VLAN interfaces
    vlan_interfaces=$(ovs-vsctl list-ports $(ovs-vsctl list-br))

    # If no VLAN interfaces exist, display a message
    if [ -z "$vlan_interfaces" ]; then
        dialog --msgbox "No VLAN interfaces found." 6 40
        log "No VLAN interfaces to set IP on."
        return
    fi

    # Let the user select a VLAN interface
    vlan_iface=$(dialog --menu "Select VLAN Interface" 15 50 10 $(awk '{print NR " " $0}' <<< "$vlan_interfaces") 2>&1 >/dev/tty)
    vlan_iface=$(sed -n "${vlan_iface}p" <<< "$vlan_interfaces")

    # Prompt user for IP address and subnet mask
    ip_address=$(dialog --inputbox "Enter the IP address for VLAN $vlan_iface (e.g., 192.168.1.100/24):" 8 40 3>&1 1>&2 2>&3)
    cancel_check

    # Validate the entered IP address
    if ! validate_ip_or_cidr "$ip_address"; then
        log "Invalid IP address format for $vlan_iface: $ip_address"
        dialog --msgbox "Invalid IP address format." 6 40
        return
    fi

    # Apply the IP address to the VLAN interface
    if ip addr add "$ip_address" dev "$vlan_iface"; then
        log "IP address $ip_address set on VLAN interface $vlan_iface."
        dialog --msgbox "IP address $ip_address set on VLAN interface $vlan_iface." 6 40
    else
        log "Failed to set IP address $ip_address on VLAN interface $vlan_iface."
        dialog --msgbox "Failed to set IP address on VLAN interface $vlan_iface. Check logs." 6 40
    fi
}

list_bridges() {
    # Use ovs-vsctl to get a list of bridges
    bridges=$(ovs-vsctl list-br)

    # Check if any bridges exist
    if [ -z "$bridges" ]; then
        dialog --msgbox "No Open vSwitch bridges found." 6 40
        log "No OVS bridges to display."
    else
        # Create a list with numbers for each bridge
        bridge_options=()
        counter=1
        while IFS= read -r bridge; do
            bridge_options+=("$counter" "$bridge")
            counter=$((counter + 1))
        done <<< "$bridges"

        # Display the list of bridges
        dialog --menu "Available Open vSwitch Bridges" 15 50 10 "${bridge_options[@]}" 2>&1 >/dev/tty

        log "Displayed list of OVS bridges."
    fi
}

# Function to gather network interface information and display it
show_interface_details() {
    # Get a list of network interfaces
    interfaces=$(list_interfaces)

    # If no interfaces found, log and display a message
    if [[ -z "$interfaces" ]]; then
        log "No network interfaces found."
        dialog --msgbox "No network interfaces found. Please check your network configuration." 6 60
        clear
        return
    fi

    # Collect details for each interface
    interface_details=""
    while IFS= read -r interface; do
        # Collect interface details
        status=$(cat /sys/class/net/$interface/operstate)  # UP or DOWN
        type=$(ethtool $interface | grep "Port" | awk '{print $2}')  # Physical or virtual
        speed=$(ethtool $interface | grep "Speed" | awk '{print $2}')  # Link speed

        # Format the details for display
        interface_details+="Interface: $interface\nStatus: $status\nType: $type\nSpeed: $speed\n\n"
    done <<< "$interfaces"

    # Display the details in a dialog box
    dialog --msgbox "$interface_details" 20 60
}

# Function to monitor INPUT and OUTPUT traffic
monitor_traffic() {
    while true; do
        interface_data=""
        
        # Loop through each interface and collect traffic statistics
        for interface in $(ip -o link show | awk -F': ' '{print $2}'); do
            rx_bytes=$(cat /sys/class/net/$interface/statistics/rx_bytes)
            rx_packets=$(cat /sys/class/net/$interface/statistics/rx_packets)
            tx_bytes=$(cat /sys/class/net/$interface/statistics/tx_bytes)
            tx_packets=$(cat /sys/class/net/$interface/statistics/tx_packets)
            
            interface_data+="Interface: $interface\n"
            interface_data+="  RX packets: $rx_packets, RX bytes: $rx_bytes\n"
            interface_data+="  TX packets: $tx_packets, TX bytes: $tx_bytes\n\n"
        done

        # Display the traffic statistics using dialog's msgbox (which has an OK button)
        dialog --title "Network Traffic Monitoring" --msgbox "$interface_data" 20 60
        
        # Ask if user wants to refresh or exit
        dialog --yesno "Do you want to refresh the data?" 7 40
        if [[ $? -ne 0 ]]; then
            break  # Exit the loop if user chooses "No"
        fi
    done
}

# Function to display network protocol statistics (TCP/UDP)
show_protocol_statistics() {
    # Get the number of TCP connections
    tcp_connections=$(ss -s | grep "TCP:" | awk '{print $2 " connections"}')
    
    # Get the number of UDP packets sent and received
    udp_stats=$(cat /proc/net/snmp | grep "Udp:" | tail -n 1 | awk '{print "UDP packets received: " $2 ", UDP packets sent: " $5}')
    
    # Display the results in a dialog box
    dialog --title "Network Protocol Statistics" --msgbox "TCP: $tcp_connections\n$udp_stats" 10 60
}

# Function to display the IP addresses assigned to each interface
show_ip_addresses() {
    # Get a list of interfaces
    interfaces=$(ip -o link show | awk -F': ' '{print $2}')
    
    ip_info=""

    # Loop through each interface to get its IP addresses
    for interface in $interfaces; do
        # Get the IP addresses (both IPv4 and IPv6) assigned to the interface
        ip_addresses=$(ip -o addr show "$interface" | awk '{print $4}')
        
        # Append the interface and its IP addresses to the information string
        ip_info+="Interface: $interface\n"
        if [[ -z "$ip_addresses" ]]; then
            ip_info+="  No IP addresses assigned\n"
        else
            for ip in $ip_addresses; do
                ip_info+="  IP address: $ip\n"
            done
        fi
        ip_info+="\n"
    done

    # Display the IP addresses in a dialog box
    dialog --title "IP Addresses" --msgbox "$ip_info" 20 60
}

# Function to display real-time bandwidth for each network interface continuously
show_bandwidth() {
    # Enable keypress detection
    trap "exit" INT  # Handle CTRL+C gracefully
    while true; do
        # Check if the user pressed the "q" key
        read -t 1 -n 1 key
        if [[ $key == "q" ]]; then
            break  # Exit the loop if "q" is pressed
        fi
        
        bandwidth_info="Press 'q' to quit\n\n"

        # Loop through each interface and collect traffic statistics
        for interface in $(ip -o link show | awk -F': ' '{print $2}'); do
            # Get the current bytes received and transmitted
            rx_bytes_start=$(cat /sys/class/net/$interface/statistics/rx_bytes)
            tx_bytes_start=$(cat /sys/class/net/$interface/statistics/tx_bytes)

            # Sleep for 1 second
            sleep 1

            # Get the new bytes received and transmitted after 1 second
            rx_bytes_end=$(cat /sys/class/net/$interface/statistics/rx_bytes)
            tx_bytes_end=$(cat /sys/class/net/$interface/statistics/tx_bytes)

            # Calculate the difference (i.e., the bandwidth usage in bytes per second)
            rx_bandwidth=$((rx_bytes_end - rx_bytes_start))
            tx_bandwidth=$((tx_bytes_end - tx_bytes_start))

            # Convert to kilobytes per second (KBps)
            rx_kbps=$((rx_bandwidth / 1024))
            tx_kbps=$((tx_bandwidth / 1024))

            # Append the interface and its bandwidth statistics to the information string
            bandwidth_info+="Interface: $interface\n"
            bandwidth_info+="  Incoming bandwidth: ${rx_kbps} KBps\n"
            bandwidth_info+="  Outgoing bandwidth: ${tx_kbps} KBps\n\n"
        done

        # Display the bandwidth information in an infobox that auto-refreshes
        dialog --title "Real-Time Bandwidth" --infobox "$bandwidth_info" 20 60
    done
    clear
    echo "Real-time bandwidth monitoring stopped."
}

# Initialize both nftables and Open vSwitch
initialize() {
    ensure_nftables
    ensure_ovs
    ensure_nat_table
    ensure_filter_chains
    ensure_nat_chains
}

# Function to display Network Configuration menu
network_configuration_menu() {
    while true; do
        choice=$(dialog --clear --backtitle "Network Configuration" \
                        --title "Network Configuration Menu" \
                        --menu "Choose an option:" 15 50 5 \
                        1 "Change DNS" \
                        2 "Change Hostname" \
                        3 "Set Static IP" \
                        4 "Enable DHCP" \
                        5 "Add/Delete Routes" \
                        6 "Back to Main Menu" 3>&1 1>&2 2>&3)

        cancel_check

        case $choice in
            1) change_dns ;;
            2) change_hostname ;;
            3) set_static_ip ;;
            4) enable_dhcp ;;
            5) add_delete_routes ;;
            6) main_menu ;;
            *) dialog --msgbox "Invalid selection. Please try again." 6 40 ;;
        esac
    done
}


# Function to display manage NFTables
nftables_menu() {
    local choice=$(dialog --menu "NFTables Management" 15 50 9 \
        1 "Configure CT State Rule" \
        2 "Configure ICMP Rule" \
        3 "Configure IP Rule" \
        4 "Configure Masquerade Rule" \
        5 "Configure DNAT Rule" \
        6 "Add Custom Rule" \
        7 "Set Default Chain Policy" \
        8 "List Rules" \
        9 "Back to Main Menu" 3>&1 1>&2 2>&3)

    case $choice in
        1) configure_ct_state_rule ;;
        2) configure_icmp_rule ;;
        3) configure_ip_rule ;;
        4) configure_masquerade_rule ;;
        5) configure_dnat_rule ;;
        6) configure_custom_rule ;;
        7) set_default_chain_policy ;;
        8) list_rules ;;
        9) main_menu ;;
    esac
}

# Function to display vSwitch Management Menu
ovs_menu() {
    local choice=$(dialog --menu "Open vSwitch Management" 15 50 7 \
        1 "Add Bridge" \
        2 "Remove Bridge" \
        3 "Add Port to Bridge" \
        4 "Remove Port from Bridge" \
        5 "Turn Off Port" \
        6 "Turn On Port" \
        7 "Configure Port Mode (Trunk/Access)" \
        8 "Create Interface Vlan"\
        9 "Set IP On Vlan"\
        10 "Show Existing Bridges" 3>&1 1>&2 2>&3)

    case $choice in
        1) add_bridge ;;
        2) remove_bridge ;;
        3) add_port_to_bridge ;;
        4) remove_port_from_bridge ;;
        5) toggle_port_state down ;;
        6) toggle_port_state up ;;
        7) configure_port_mode ;;
        8) create_vlan_interface ;;
        9) set_ip_on_vlan ;;
        10) list_bridges ;;
    esac
}

# Function to display a menu with monitoring options
monitoring_menu() {
    local choice=$(dialog --menu "Monitoring" 15 50 3 \
        1 "Show Interface Details" \
        2 "Monitor Traffic" \
        3 "Show Protocol Statistics(TCP/UDP)" \
        4 "Show IP Addresses" \
        5 "Show Bandwidth" \
        6 "Back to Main Menu" 3>&1 1>&2 2>&3)

    case $choice in
        1) show_interface_details ;;
        2) monitor_traffic ;;
        3) show_protocol_statistics ;;
        4) show_ip_addresses ;;
        5) show_bandwidth ;;
        6) main_menu ;;
    esac
}

# Main menu function to present options for network configuration
main_menu() {
    while true; do
        choice=$(dialog --clear --backtitle "Network Configuration" \
                        --title "Main Menu" \
                        --menu "Choose an option:" 15 50 6 \
                        1 "Network Configuration" \
                        2 "NFTables Management" \
                        3 "Open vSwitch Management" \
                        4 "Monitoring" \
                        5 "Exit" 3>&1 1>&2 2>&3)

        cancel_check

        case $choice in
            1) network_configuration_menu ;;
            2) nftables_menu ;;
            3) ovs_menu ;;
            4) monitoring_menu ;;
            5) exit 0 ;;
            *) dialog --msgbox "Invalid selection. Please try again." 6 40 ;;
        esac
    done
}


# Start script
initialize
main_menu