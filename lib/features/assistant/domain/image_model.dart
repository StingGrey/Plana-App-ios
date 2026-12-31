import '../../generate/models.dart' show isNaiModel, isNai5Model;

String agentImageModel(String displayModel) {
  if (isNai5Model(displayModel)) return 'nai_v5_full';
  return 'nai_v45_full';
}

bool assistantSupportsModel(String displayModel) => isNaiModel(displayModel);
