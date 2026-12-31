import '../../../core/net/gen_abort.dart';
import '../agent_trace.dart';
import '../custom_endpoint.dart' show CustomEndpoint;
import '../domain/agent_event.dart';
import '../domain/turn_request.dart';
import '../llm/http_provider.dart' show llmProviderFor;
import '../tools/tool_context.dart' show OnlineTags, TagLookup;
import '../tools/web_search.dart' show WebAccess;
import 'local_runtime.dart';

/// 跑一轮 AI 对话。事件序列见 [AgentEvent]:中间若干工具 / 增量事件,最后一个必是
/// [AgentDone];失败以 [AgentFailure] 结束流。只有 listen 之后才发请求。
abstract interface class AgentRuntime {
  /// 调试记录里的路线名。
  String get route;

  /// [trace] 由 runtime 填系统提示、消息、每一跳这些只有它看得见的细节。
  Stream<AgentEvent> run(
    AgentTurnRequest request, {
    AgentTrace? trace,
    GenAbort? abort,
  });
}

AgentRuntime agentRuntimeFor({
  required CustomEndpoint endpoint,
  TagLookup? offline,
  OnlineTags? online,
  WebAccess? web,
}) => LocalAgentRuntime(
  provider: llmProviderFor(endpoint),
  route: AgentTrace.routeCustom,
  offline: offline,
  online: online,
  web: web,
);
