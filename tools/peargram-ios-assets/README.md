# PearGram iOS release

- Native layer 236 (server admits layers 220–237); no fake layer override.
- Direct first/add-account binding to PearGram (DC 2, pinned RSA public key, port 2398).
- Original Android launcher artwork and original three static verification vectors.
- Local badge rendering does not synthesize verification; IDs supplied by server only.
- Independent standard verification, collectible status and custom verification remain separate in the existing title/profile UI.
- Public share URL fallback: https://pear-me.duckdns.org/. Existing internal protocol URL compatibility and upstream license notices retained.
- Output unsigned IPA; requires valid Apple signing for a device. Runtime login, profile and cold-start behavior must be checked on an actual iPhone.
