#cloud-config
users:
  - name: migrate
    sudo: ALL=(ALL) NOPASSWD:ALL
    shell: /bin/bash
    ssh_authorized_keys:
      - ${SSH_PUB_KEY}
packages:
  - open-vm-tools
write_files:
  - path: /usr/local/sbin/set-static-ip.sh
    permissions: "0755"
    content: |
      #!/bin/bash
      set -eu
      DEV=$(nmcli -t -f DEVICE,TYPE device status | awk -F: '$2=="ethernet"{print $1; exit}')
      CON=$(nmcli -g GENERAL.CONNECTION device show "$DEV")
      DNS=$(nmcli -g IP4.DNS device show "$DEV" | tr '|' ' ')
      nmcli connection modify "$CON" ipv4.method manual ipv4.addresses ${SOURCE_IP}/${SOURCE_PREFIX} ipv4.gateway ${SOURCE_GATEWAY} ipv4.dns "$DNS"
      nmcli connection up "$CON"
  - path: /etc/systemd/system/udn-demo-http.service
    content: |
      [Unit]
      Description=Serve the payload checksum on port 8080
      After=network-online.target
      [Service]
      ExecStart=/usr/bin/python3 -m http.server 8080 --directory /var/lib/udn-demo
      Restart=always
      [Install]
      WantedBy=multi-user.target
runcmd:
  - [ mkdir, -p, /var/lib/udn-demo ]
  - [ bash, -c, "openssl enc -aes-256-ctr -md sha256 -pass pass:${PAYLOAD_TOKEN} -nosalt < <(head -c 67108864 /dev/zero) > /var/tmp/payload.bin" ]
  - [ bash, -c, "sha256sum /var/tmp/payload.bin > /var/lib/udn-demo/payload.sha256" ]
  - [ systemctl, daemon-reload ]
  - [ systemctl, enable, --now, vmtoolsd, udn-demo-http ]
  - [ /usr/local/sbin/set-static-ip.sh ]
