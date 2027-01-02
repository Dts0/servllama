/// Exact options in the locked llama.cpp v1.2.0 argument parser.
/// Manual leaves existing custom arguments/environment unchanged.
enum LlamaSpeculativeMode {
  manual(null),
  disabled('none'),
  mtp('draft-mtp'),
  draftSimple('draft-simple'),
  dflash('draft-dflash'),
  dflash2('draft-dflash2'),
  dspark('draft-dspark'),
  ngramMod('ngram-mod');

  const LlamaSpeculativeMode(this.cliValue);
  final String? cliValue;
  bool get usesDraft =>
      this == draftSimple ||
      this == dflash ||
      this == dflash2 ||
      this == dspark;
  bool get canSelectDraft => usesDraft || this == mtp;
  bool get hasDraftDepth => canSelectDraft;
  bool get enabled => this != manual && this != disabled;
}

/// The pinned MobiInfer MoE runtime uses different names from llama.cpp.
/// In particular DFlash2 is 'dflash', and DFlashSpine is 'dspine'.
/// The fixed HQ2 main GGUF has no MTP head, so self-MTP is not an option.
enum MobiInferSpeculativeMode {
  auto,
  disabled,
  bundledSpine,
  dflash2,
  dspark;

  bool get usesExternalDraft => this == dflash2 || this == dspark;
}
