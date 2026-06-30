# add a normalization value column for processing PET data

################################
# IMPORTS
################################

suppressMessages(library(ADNIMERGE))
suppressMessages(library(dplyr))
suppressMessages(library(lubridate))
suppressMessages(library(optparse))

################################
# GLOBAL VARIABLES
################################

OPTIONS <- c("adni_av1451")

################################
# PARSE ARGUMENTS FUNCTIONS
################################

format.help <- function(helpstring) {
  return (paste(strwrap(helpstring, prefix='\t\t', initial=''), collapse='\n'))
}

parse.args <- function() {
  
  parser <- OptionParser()
  
  h <- 'Input PET table, created by create_pet_table.py.'
  parser <- add_option(parser,
                       opt_str = c('-i', '--input'),
                       action = 'store',
                       type = 'character',
                       help = format.help(h))
  
  h <- 'Output path (CSV).'
  parser <- add_option(parser,
                       opt_str = c('-o', '--output'),
                       action = 'store',
                       type = 'character',
                       help = format.help(h))
  
  h <- sprintf('Method for determining normalization.  Options are: %s.', OPTIONS)
  parser <- add_option(parser,
                       opt_str = c('-m', '--method'),
                       action = 'store',
                       type = 'character',
                       help = format.help(h))
  
  args <- parse_args(parser)
  
  # check arguments
  for (arg in c('input', 'output', 'method')){
    if (is.null(args[[arg]])) {
      cat('\n\n', 'INVALID ARGUMENTS:', '\n', sep='')
      print(sprintf('Argument --%s must be provided!', arg))
      print_help(parser)
      quit()
    }
  }
  
  if (! args$method %in% OPTIONS) {
    cat('\n\n', 'INVALID ARGUMENTS:', '\n', sep='')
    print(sprintf('Method "%s" not recognized; exiting.', arg))
    print_help(parser)
    quit()
  }
  
  return(args)
}


################################
# MAIN FUNCTION
################################

main <- function(input, output, method) {
  
  # print statement
  cat("\n")
  cat("Adding normalization value for PET table\n")
  cat("----------------------------------------\n")
  cat(sprintf("Input: %s", input), '\n')
  cat(sprintf("Output: %s", output), '\n')
  cat(sprintf("Method: %s", method), '\n')
  
  # main
  path <- input
  df <- read.csv(path)
  N.orig <- nrow(df)
  cols.orig <- colnames(df)
  
  if (method == 'adni_av1451') {
    
    cat("\n")
    cat(sprintf("Method: %s", method), "\n")
    cat("Description: Loading GM SUVR in the cerebellum from `ADNIMERGE::ucberkeleyav1451`.\n")
    cat("Keeping images with a value dated within 30 days of scan acquisition.\n")
    
    # merge in the UC Berkeley AV1451 analysis
    df$RID <- substr(df$Subject, nchar(df$Subject) - 3, nchar(df$Subject))
    petrecord <- ucberkeleyav1451[, c("RID", "EXAMDATE", "INFERIORCEREBELLUM_SUVR")]
    colnames(petrecord) <- c("RID", "IDAExamDate", "REFERENCE")
    petrecord$RID <- as.character(petrecord$RID)
    petrecord$IDAExamDate <- as_datetime(ymd(petrecord$IDAExamDate))
    df <- left_join(df, petrecord, by='RID')
    
    # select the closest record for each image
    df$AcqExamDiff <- abs(difftime(df$DatePET, df$IDAExamDate, units='days'))
    RETURN.DF <- group_by(df, Subject, SessionPETLong) %>% slice_min(AcqExamDiff)
    
    # remove records beyond a gap
    gap <- 30 # days
    RETURN.DF <- RETURN.DF[RETURN.DF$AcqExamDiff < gap, ]
  }
  
  cat('\n')
  cat(sprintf("Original N: %s", N.orig), '\n')
  cat(sprintf("Final N: %s", nrow(RETURN.DF)), '\n')
  cat('\n')
  
  write.csv(RETURN.DF, output, quote=F, row.names=F)
}

################################
# RUN MAIN
################################

args <- parse.args()
main(input = args$input, output=args$output, method=args$method)
