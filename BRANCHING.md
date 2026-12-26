# Branches

- `main` is the current stable, signed Perch release.
- `beta` is development for the next Perch release, including Smart Perch work.
- `feature/*` branches start from and return to `beta`.
- `smart/*` branches also start from and return to `beta`.
- `smart-perch` is legacy compatibility only. Do not develop on it or merge it
  back after the unified release.

All releases use `vX.Y.Z` tags and the appcast on `main`.

## Betas

Beta testers get betas and normal releases, whichever is newest. Perch asks everyone once, and the
switch is in Labs, which five clicks on "Made by" in General settings unlock.

- **Beta:** on `beta`, `./Scripts/release.sh X.Y.Z-beta.N`, N being 1 to 9. It uses the X.Y.Z entry
  in `Resources/ReleaseNotes.json`, and adds one commit to `main`, for the appcast.
- **Finished:** merge `beta` into `main`, then on `main`, `./Scripts/release.sh X.Y.Z`. It replaces
  the betas for everyone.
- **Quick fix for everyone:** fix and release it on `main`, then merge `main` into `beta` so the next
  beta has it too.

The script refuses a beta that lacks the last release, and a release that lacks its own last beta.

After publishing the first unified release, run:

```sh
./Scripts/publish-smart-perch-bridge.sh X.Y.Z
```

That replaces only `appcast.xml` on the legacy branch. Existing Smart Perch
installs receive the unified app once, whose bundled feed then follows `main`.
Keep the branch afterward so installations that were offline can still migrate.
