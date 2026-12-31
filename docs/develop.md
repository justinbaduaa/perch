# Building Perch

`./build.sh` builds `build/Perch.app` and `build/Perch.dmg`. Builds from a checkout are version 0.1 and never update themselves.

Permissions survive updates because every build is signed with Perch's own certificate, `~/.config/perch/perch.p12`. Without that file `build.sh` signs ad-hoc, and each build asks again.

## Test and run

```sh
./scripts/perch-swift test                              # reads a fixture chat.db
./scripts/perch-fixture                                 # make build/fixture/chat.db
open build/Perch.app --env PERCH_DB="$PWD/build/fixture/chat.db"  # run on the fixture; sends only pretend
```

Use `./scripts/perch-swift` for builds and tests. It temporarily patches Beeper's SwiftPM checkout to require a unique match for inline replies and press each tapback at most once. Messages needs time to save a reaction before Escape closes its picker. Perch waits for the picker to close on its own and uses Escape only if it stays open. It checks the saved reaction before offering a retry. The script reverses the patch on exit.

## Signing certificate

To make local builds keep their permissions, create a code-signing certificate once:

```sh
mkdir -p ~/.config/perch
umask 077
TMP=$(mktemp -d)
openssl req -x509 -newkey rsa:2048 -nodes -keyout "$TMP/perch.key" -out "$TMP/perch.crt" -days 3650 \
  -subj "/CN=Perch" \
  -addext "basicConstraints=critical,CA:TRUE" \
  -addext "keyUsage=critical,digitalSignature,keyCertSign" \
  -addext "extendedKeyUsage=critical,codeSigning"
openssl pkcs12 -export -inkey "$TMP/perch.key" -in "$TMP/perch.crt" \
  -out ~/.config/perch/perch.p12 -name Perch -passout pass:perch
rm -rf "$TMP"
```

Run `./build.sh` afterward; it should no longer print the ad-hoc signing warning.

Keep a backup of `perch.p12` and keep it out of the repo. If an installed copy was previously ad-hoc signed, this first signed build asks for permissions once more; later builds signed with the same certificate keep them. For CI, put `base64 -i ~/.config/perch/perch.p12` into the `PERCH_P12` repository secret.

## Release

```sh
git tag v0.3 && git push origin v0.3
```

GitHub then builds Perch, runs the tests and publishes Perch.dmg and Perch.zip as that version. The download link in the [README](../README.md) moves to it, and installed copies update from the zip. The certificate is the repo secret `PERCH_P12`, the base64 of `perch.p12`. Keep a copy of that file somewhere safe: a release signed with any other certificate makes everyone grant Full Disk Access and the rest again.
