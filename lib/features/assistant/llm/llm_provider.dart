/// 能对话的模型。agent 循环只认 [LlmProvider],不管背后是哪家的接口。
library;

import 'package:http/http.dart' as http;

import '../assistant_settings.dart' show ThinkLevel;
import '../domain/usage.dart';

/// 附图:MIME + base64。
typedef LlmImage = ({String mime, String data});

/// 发给模型的一条消息。[images] 只挂在本轮用户那条上,历史里的图不回带。
typedef LlmMessage = ({String role, String content, List<LlmImage> images});

/// 回复文字:正文 + 原生思考。
typedef LlmText = ({String text, String reasoning});

class LlmRequest {
  const LlmRequest({
    required this.system,
    required this.messages,
    this.think = ThinkLevel.auto,
    this.turnStart = 0,
    this.stable = 0,
  });

  final String system;
  final List<LlmMessage> messages;
  final ThinkLevel think;

  /// `messages[turnStart]` 是本轮的用户消息,前面是历史,后面是这一轮里的工具往返与回灌。
  final int turnStart;

  /// 开头这么多条以后几轮都**逐字不变**(更早的历史:提示词代码块已经剥掉了、
  /// 窗口也还没往前挪)。要手动打缓存点的接口(Claude)在这儿多打一个,
  /// 下一轮从这儿读 —— 历史末尾那个点到下一轮多半已经对不上了(见 `historyFenceIds`)。
  /// 0 = 不知道。
  final int stable;
}

/// 按 token 预算调思考的几家(Gemini 2.x、Gemini 的 OpenAI 兼容口、通义)共用的表。
/// 越往上给得越多,而且严格递增 —— 两档撞在一起等于白给一档。「最高」给到 2.5 Pro
/// 的上限 32768;2.5 Flash 只到 24576,在它上面选「最高」由 Google 报错(不按模型删档)。
int thinkBudget(ThinkLevel l) => switch (l) {
  ThinkLevel.off => 0,
  ThinkLevel.minimal => 512,
  ThinkLevel.low => 1024,
  ThinkLevel.auto || ThinkLevel.medium => 8192,
  ThinkLevel.high => 16384,
  ThinkLevel.xhigh => 24576,
  ThinkLevel.max => 32768,
};

/// 模型支持什么。界面按它置灰对应的设置。
class LlmCapabilities {
  const LlmCapabilities({required this.streaming, required this.thinking});

  /// 回复能边写边显示。
  final bool streaming;

  /// 思考等级会随请求发出。
  final bool thinking;
}

abstract interface class LlmProvider {
  LlmCapabilities get capabilities;

  /// 选的档位发送时换成了别的档(整个格式没有这档,或这个模型关不掉思考),
  /// 说一句换成了什么;原样发的返回 null。
  String? thinkNote(ThinkLevel level);

  /// 发一次对话。
  ///
  /// [stream] 为 true 时边收边吐,每帧是**到此刻为止的全量**;为 false 时收完只吐一帧。
  /// 最后一帧就是整段回复(正文里的 `<Think>` 段与围栏原样留着,由调用方解析)。
  /// [timeout] 是等响应头、两帧之间、等整段各自的上限;null = 不限。
  /// [onUsage] 在收完、最后一帧之前调一次,带这次请求的用量;接口没报就不调。
  /// 失败抛 `AgentFailure`,内容是原始错误。
  Stream<LlmText> chat(
    LlmRequest request, {
    required http.Client client,
    bool stream = true,
    Duration? timeout,
    void Function(TokenUsage usage)? onUsage,
  });
}
