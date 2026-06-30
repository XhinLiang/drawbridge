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
