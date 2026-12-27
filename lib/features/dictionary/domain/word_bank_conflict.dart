typedef WordBankChange = ({
  String word,
  String payload,
  int savedAtMs,
  int revision,
  String opId,
});

typedef WordBankConflict = ({
  WordBankChange local,
  WordBankChange remote,
  int recordedAtMs,
});
