import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:plana_app/core/app_info.dart';
import 'package:plana_app/core/net/backend_http.dart';

void main() {
  test('backendHttpClient 只对 /api/ 路径附带 X-App-Version 且不覆盖已有头', () async {
    final seen = <http.Request>[];
    await http.runWithClient(
      () async {
        final c = backendHttpClient();
        try {
          await c.get(Uri.parse('https://b.test/api/nai-status'));
          await c.get(
            Uri.parse('https://b.test/api/app/releases'),
            headers: {kAppVersionHeader: '9.9.9'},
          );
          await c.get(Uri.parse('https://safebooru.org/index.php?page=dapi'));
        } finally {
          c.close();
        }
      },
      () => MockClient((req) async {
        seen.add(req);
        return http.Response('{}', 200);
      }),
    );

    expect(seen, hasLength(3));
    expect(seen[0].headers[kAppVersionHeader], kAppVersion);
    expect(seen[1].headers[kAppVersionHeader], '9.9.9');
    expect(seen[2].headers.containsKey(kAppVersionHeader), isFalse);
  });
}
