/// One entry in the AI-model picker. `providerValue` is what gets sent to the
/// backend's `provider` form field on /generate-room, using the names
/// generation.py already understands.
class AiModel {
  final String providerValue;
  final String title;
  final String subtitle;

  const AiModel({
    required this.providerValue,
    required this.title,
    required this.subtitle,
  });

  /// Used until another model is picked.
  static const muse = AiModel(
    providerValue: 'openrouter',
    title: 'Muse Image',
    subtitle: 'Meta image model via OpenRouter - ~0.35 THB/image',
  );

  static const gemini = AiModel(
    providerValue: 'gemini',
    title: 'Gemini 3.1 Flash Image',
    subtitle: 'Highest quality, real AI redesign - ~2.3 THB/image',
  );

  static const all = [muse, gemini];
}
