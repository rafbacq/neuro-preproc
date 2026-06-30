# Fixes applied to `process_gm_ants.sh`

`pipeline/stageC_structural/process_gm_ants.sh` is the lab VBM-tail script
(`vendor/tom_t1_pipeline2/process_gm_ants.sh`) with the following corrections.
The vendored original is kept untouched for reference.

| # | Bug | Fix |
|---|-----|-----|
| 1 | `add_to_json -h` called `handle_fast_output_usage`, which is undefined in this script (it lives in `helpers.sh`). `-h` would crash with "command not found". | call `add_to_json_usage` |
| 2 | Dependency check listed `antsApplyTransforms fslmaths CreateJacobianDeterminantImage` but the modulation step uses **`ImageMath`**, so a missing ImageMath wasn't caught up-front. | add `ImageMath` to `SOFTWARE_NEEDED` |
| 3 | `JACOBIAN_CREATED` was only assigned inside the "`-j` not provided" branch, then tested later with `[[ $JACOBIAN_CREATED == '1' ]]`. Under `set -u`/strict shells that's an unbound-variable read. | initialise `JACOBIAN_CREATED=0` near the top |
| 4 | Final JSON wrote `\"Reference\": \"$REFERNCE\"` — a typo'd, always-empty variable. | `$REFERNCE` → `$REFERENCE` |
| 5 | **(latent)** Jacobian modulation ran `ImageMath 3 $TEMPFILE m $JACOBIAN $OUTPUT_ONLY_WARP`. `$OUTPUT_ONLY_WARP` is only set when `-A` is passed; in light mode it is empty, so modulation silently multiplied by nothing. The warped image to modulate is already in `$TEMPFILE`. | `$OUTPUT_ONLY_WARP` → `$TEMPFILE` |
| 6 | Shebang was `#!/bin/sh` but the script uses bash arrays and `[[ ]]`; on Debian/Ubuntu `/bin/sh` is dash and would fail. | `#!/bin/sh` → `#!/bin/bash` |

Fixes 1–4 were called out by the PM; 5–6 were found while wiring the script into
Stage C (the longitudinal wrapper drives `process_gm_ants.sh` without `-A` in the
default path, which is exactly where bug #5 bites).

Verify:

```bash
bash -n pipeline/stageC_structural/process_gm_ants.sh   # syntax
diff <(grep -v '^#' vendor/tom_t1_pipeline2/process_gm_ants.sh) \
     <(grep -v '^#' pipeline/stageC_structural/process_gm_ants.sh)
```
