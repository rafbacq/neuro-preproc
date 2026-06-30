#!/usr/bin/env Rscript
#
# Stage E (harmonize): longitudinal ComBat on the assembled feature matrices
# (VBM GM, ROI SUVR, NMF components, ...). Removes scanner/site batch effects
# while preserving biological covariates and the within-subject longitudinal
# structure (random subject intercept), per Beer et al. 2020 (longCombat).
#
# Inputs:
#   --features  wide CSV: one row per (subject, session); id columns + feature columns
#   --covars    CSV with: subject_id, session_id, scanner (batch), age, sex, dx, icv
#   --idvars    comma list of id columns in --features            (default: bids_sub,bids_ses)
#   --batch     batch column name in --covars                     (default: scanner)
#   --preserve  comma list of covariates to PRESERVE              (default: age,sex,dx,icv)
#   --timevar   time/visit column for the longitudinal term       (default: session_index)
#   --out       output harmonized CSV
#
# Usage:
#   Rscript longcombat.R --features vbm_gm_wide.csv --covars covars.csv \
#       --out vbm_gm_combat.csv
#
# Requires: longCombat (github jcbeer/longCombat), data.table, optparse.

suppressMessages({
  library(optparse)
  library(data.table)
})

opt <- parse_args(OptionParser(option_list = list(
  make_option("--features", type = "character"),
  make_option("--covars",   type = "character"),
  make_option("--idvars",   type = "character", default = "bids_sub,bids_ses"),
  make_option("--batch",    type = "character", default = "scanner"),
  make_option("--preserve", type = "character", default = "age,sex,dx,icv"),
  make_option("--timevar",  type = "character", default = "session_index"),
  make_option("--out",      type = "character")
)))

for (req in c("features", "covars", "out"))
  if (is.null(opt[[req]])) stop(sprintf("--%s is required", req))

idvars   <- strsplit(opt$idvars,   ",")[[1]]
preserve <- strsplit(opt$preserve, ",")[[1]]

feat <- fread(opt$features)
cov  <- fread(opt$covars)

# join features + covariates on the id columns
setkeyv(feat, idvars); setkeyv(cov, idvars)
dat <- merge(feat, cov, by = idvars)
if (nrow(dat) == 0) stop("no rows after joining features and covariates on idvars")

feature_cols <- setdiff(names(feat), idvars)
message(sprintf("features: %d | observations: %d | batches: %d",
                length(feature_cols), nrow(dat),
                length(unique(dat[[opt$batch]]))))

# derive a numeric subject id and a time index if absent
dat[, .subject := as.integer(factor(get(idvars[1])))]
if (!opt$timevar %in% names(dat)) {
  setorderv(dat, c(idvars[1], idvars[2]))
  dat[, (opt$timevar) := seq_len(.N) - 1L, by = idvars[1]]
}

if (!requireNamespace("longCombat", quietly = TRUE)) {
  stop(paste("Package 'longCombat' not installed.\n",
             "install.packages('devtools'); devtools::install_github('jcbeer/longCombat')"))
}
suppressMessages(library(longCombat))

# preserved biological signal goes on the RHS of the formula; batch is separate.
form <- as.formula(paste("~", paste(preserve, collapse = " + ")))

message("running longCombat (random subject intercept)...")
fit <- longCombat(
  idvar     = ".subject",
  timevar   = opt$timevar,
  batchvar  = opt$batch,
  features  = feature_cols,
  formula   = form,
  ranef     = "(1|.subject)",
  data      = dat
)

harmonized <- as.data.table(fit$data_combat)
out <- cbind(dat[, ..idvars], harmonized[, ..feature_cols])
fwrite(out, opt$out)
message(sprintf("wrote %s (%d rows x %d features)", opt$out, nrow(out), length(feature_cols)))
