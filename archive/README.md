# archive

Configurations taken out of the image, kept so they can be restored by hand
(`cp -a archive/<dir>/. <where it came from>`).

- `networkd/` — the two `systemd-networkd` profiles that used to give the router
  its LAN address, its DHCP server and its WAN lease. Landscape now owns the
  interfaces, so leaving these in `/usr/lib/systemd/network` would have it fight
  a second IP configuration.
- `dnsmasq/` — the LAN resolver (`10.10.10.1:53`, authoritative for
  `router.lan`) and its unit. Landscape answers LAN DNS itself now.

Both come back with a `bootc rollback` as well, since `/usr` is what changes.
