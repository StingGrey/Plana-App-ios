/// 从用户配置的接口中选择对话或出图模型。
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/store/app_stores.dart';
import '../../core/store/prefs_store.dart';
import 'custom_endpoint.dart';
import 'image_gen/image_models.dart' show assistantImageModelProvider;
import 'llm/http_provider.dart' show llmProviderFor;
import 'llm/llm_provider.dart' show LlmCapabilities;

class AgentModelChoice {
  const AgentModelChoice({required this.key, required this.name});
  final String key;
  final String name;
}

const kCustomKeyPrefix = 'custom:';

String customModelKey(String endpointId, [String model = '']) =>
    '$kCustomKeyPrefix$endpointId${model.isEmpty ? '' : '/$model'}';

/// 选中图像模型时存这个前缀加图像模型的 key(见 `image_gen/image_models.dart`)。
/// 同一个偏好键:选了图像模型就不走对话模型,发的话直接交给它出图。
const kImageKeyPrefix = 'image:';

/// 选中的是不是图像模型;是就给出图像模型的 key。
String? imageChoiceKeyOf(String key) => key.startsWith(kImageKeyPrefix)
    ? key.substring(kImageKeyPrefix.length)
    : null;

/// 接口 id 和模型之间的分隔:`/`,iOS 版早先存的是 `:`。接口 id 里两样都没有,
/// 所以 id 后的**第一个** `/` 或 `:` 就是分隔(模型名里可能还有,如 `qwen3:8b`)。
int _customSplit(String rest) {
  final m = RegExp('[/:]').firstMatch(rest);
  return m?.start ?? -1;
}

/// 选中的是不是自定义接口;是就给出接口 id。
String? customEndpointIdOf(String key) {
  if (!key.startsWith(kCustomKeyPrefix)) return null;
  final rest = key.substring(kCustomKeyPrefix.length);
  final i = _customSplit(rest);
  return i < 0 ? rest : rest.substring(0, i);
}

/// 自定义接口这一条选的模型;没带模型或不是自定义接口为 null。
String? customModelOf(String key) {
  if (!key.startsWith(kCustomKeyPrefix)) return null;
  final rest = key.substring(kCustomKeyPrefix.length);
  final i = _customSplit(rest);
  return i < 0 ? null : rest.substring(i + 1);
}

/// [key] 落在 [e] 上就给出用哪个模型发的那份,模型不在了的按第一个算;不是它为 null。
CustomEndpoint? resolveCustomChoice(CustomEndpoint e, String key) {
  if (customEndpointIdOf(key) != e.id) return null;
  final m = customModelOf(key);
  return m != null && e.allModels.contains(m) ? e.forModel(m) : e;
}

const _key = 'assistant_model';

/// 空字符串表示尚未选择模型。
final assistantModelPrefProvider =
    AsyncNotifierProvider<AssistantModelPrefNotifier, String>(
      AssistantModelPrefNotifier.new,
    );

class AssistantModelPrefNotifier extends AsyncNotifier<String> {
  PrefsStore get _storage => ref.read(prefsStoreProvider);

  @override
  Future<String> build() async {
    try {
      final key = await _storage.read(key: _key) ?? '';
      if (key.isEmpty ||
          customEndpointIdOf(imageChoiceKeyOf(key) ?? key) != null) {
        return key;
      }
      // 旧版内置模型已停用，不自动改用其他接口。
      await _storage.delete(key: _key);
      return '';
    } catch (_) {
      return '';
    }
  }

  Future<void> set(String key) async {
    state = AsyncData(key);
    try {
      await _storage.write(key: _key, value: key);
    } catch (_) {
      // 存不下只影响下次冷启动,这一程照常按新选择走
    }
  }
}

final assistantModelProvider = Provider<AgentModelChoice?>((ref) {
  final pinned = ref.watch(assistantModelPrefProvider).value ?? '';
  if (ref.watch(assistantImageModelProvider) case final m?) {
    return AgentModelChoice(key: pinned, name: m.name);
  }
  final endpoint = ref.watch(assistantEndpointProvider);
  if (endpoint == null) return null;
  return AgentModelChoice(
    key: customModelKey(endpoint.id, endpoint.model),
    name: endpoint.model.isEmpty ? endpoint.displayName : endpoint.model,
  );
});

/// 没有选择可用的自定义接口时，保持未配置状态。
final assistantEndpointProvider = Provider<CustomEndpoint?>((ref) {
  final key = ref.watch(assistantModelPrefProvider).value ?? '';
  if (customEndpointIdOf(key) == null) return null;
  for (final e in ref.watch(customEndpointsProvider).value ?? const []) {
    if (resolveCustomChoice(e, key) case final r? when r.usable) return r;
  }
  return null;
});

/// 当前选的模型支持什么。界面据此置灰思考等级、逐字显示。
final assistantCapabilitiesProvider = Provider<LlmCapabilities>((ref) {
  final e = ref.watch(assistantEndpointProvider);
  return e == null
      ? const LlmCapabilities(streaming: false, thinking: false)
      : llmProviderFor(e).capabilities;
});
