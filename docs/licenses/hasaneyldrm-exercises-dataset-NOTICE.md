# hasaneyldrm/exercises-dataset Notice

Source snapshot:

- Repository: `hasaneyldrm/exercises-dataset`
- Commit: `7455efae41b330c265e7cd4b78dfa848e7ce5ebd`
- Data file: `data/exercises.json`
- Media attribution: `© Gym visual — https://gymvisual.com/`

### Catalog v8 Local Thumbnail Notice (Internal / Pre-Release Only)

For internal self-use and pre-release testing in Catalog v8, VitalStride locally
bundles deduplicated 180×180 static exercise thumbnails sourced from the pinned
commit `7455efae41b330c265e7cd4b78dfa848e7ce5ebd` (`images/*.jpg`), transcoded
to HEIC under `VitalStride/Resources/ExerciseMedia/`. No upstream animation GIFs
or `videos/` binaries are downloaded or vendored. All bundled thumbnails carry
attribution `© Gym visual — https://gymvisual.com/`.

**App Store Release Gate (NON-NEGOTIABLE):** Before any public App Store release,
VitalStride MUST either obtain a direct commercial license from Gym visual or
replace all bundled thumbnails with proprietary / commercially licensed artwork.

The raw upstream metadata file `exercises-source-data.json` has been moved out
of the production App Bundle to `docs/data/exercises-source-data.json`.

Upstream media notice, copied from the pinned upstream `NOTICE.md`:

> The exercise media (thumbnail images and animation GIFs) in this repository
> is the property of Gym visual and is redistributed there with permission.
> Its use and reuse are governed by Gym visual's Terms & Conditions of Use:
> https://gymvisual.com/content/3-terms-and-conditions-of-use

The upstream exercise data, multilingual instructions, and dataset structure
remain under the upstream MIT license copied into
`docs/licenses/hasaneyldrm-exercises-dataset-LICENSE`.
