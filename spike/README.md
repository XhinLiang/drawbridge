# Plan 3 — GO/NO-GO spike: pf local rdr + DIOCNATLOOK

This gates the whole pf architecture. Run on a real Mac with admin rights.

## Build
    cc -o spike/redirect_spike spike/redirect_spike.c
If `net/pfvar.h` is missing from your SDK, the C uses the vendored struct in
`Sources/CPFShim/pf_shim.c` as the reference layout.

## Run
Terminal A:
    ./spike/redirect_spike            # listens on 127.0.0.1:8443

Terminal B (admin):
    sudo pfctl -e
    sudo pfctl -f spike/pf.spike.conf
    nc -w2 1.1.1.1 9443               # any real public IP

## Pass criteria
Terminal A prints:  ORIGINAL DST = 1.1.1.1:9443

- GO  → the rdr fired for locally-originated traffic AND DIOCNATLOOK returned
        the original destination. Proceed with Tasks 6-9; trust the vendored
        ABI in Sources/CPFShim/pf_shim.c.
- NO-GO → stop. Either the rdr did not capture local traffic (architecture
        revision needed → NETransparentProxyProvider), or DIOCNATLOOK failed
        with ENOTTY (vendored struct size/layout mismatch → fix pf_shim.c).

## Already validated (no root needed)

The rendered ruleset PARSES under real `pfctl -n -f` (parse-only):

    pfctl -n -f /tmp/drawbridge.rules   # 0 errors

This already caught and fixed one real bug: macOS pf rejects a `user` clause on
`rdr`/nat rules (only valid on filter rules), so `PFRuleRenderer` keeps
`user != uid` on the `block` rules only.

## Open spike deliverable: rdr loop-prevention

Because `user` cannot scope rdr rules, the daemon's OWN forwarded traffic — the
DNS proxy's query to upstream:53, and the SNI proxy's relay to realserver:443 —
will itself match the rdr and loop back into the proxy. Determine the macOS-pf
mechanism to exempt the daemon's relay/forward sockets (candidates: a `no rdr`
rule keyed on a bound source, `route-to lo0`, or binding the relay so pf can
exclude it). Encode the winning form back into `PFRuleRenderer` (single source
of truth). This is the main thing to nail during the spike.
