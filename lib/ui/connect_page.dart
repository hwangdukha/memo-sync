import 'package:material_ui/material_ui.dart';

import '../src/account.dart';
import '../src/services.dart';
import 'widgets.dart';

/// 서버(WebDAV) 연결 화면. 연결되면 true를 돌려줍니다.
Future<bool> openConnectPage(BuildContext context, Services s) async {
  final ok = await Navigator.of(context).push<bool>(MaterialPageRoute(builder: (_) => ConnectPage(services: s)));
  return ok ?? false;
}

class ConnectPage extends StatefulWidget {
  const ConnectPage({super.key, required this.services});

  final Services services;

  @override
  State<ConnectPage> createState() => _ConnectPageState();
}

class _ConnectPageState extends State<ConnectPage> {
  final _url = TextEditingController();
  final _user = TextEditingController();
  final _password = TextEditingController();
  late DavPreset _preset;
  bool _busy = false;
  bool _showPassword = false;
  String? _error;

  Services get s => widget.services;

  @override
  void initState() {
    super.initState();
    final c = s.account.credentials;
    if (c != null) {
      _url.text = c.url;
      _user.text = c.user;
      _preset = davPresets.firstWhere((p) => p.url == c.url, orElse: () => davPresets.last);
    } else {
      _preset = davPresets.first;
      _url.text = _preset.url;
    }
  }

  @override
  void dispose() {
    _url.dispose();
    _user.dispose();
    _password.dispose();
    super.dispose();
  }

  void _choose(DavPreset p) {
    setState(() {
      _preset = p;
      _url.text = p.url;
      _error = null;
    });
  }

  Future<void> _connect() async {
    if (_user.text.trim().isEmpty || _password.text.isEmpty) {
      setState(() => _error = '아이디와 앱 비밀번호를 넣어 주세요.');
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    final account = s.account;
    // 다른 서버·다른 아이디로 바꾸는 경우에는 처음부터 다시 맞춥니다.
    final switching = account.connected && !_sameTarget();
    try {
      await account.connect(_url.text, _user.text, _password.text);
      if (switching) await s.sync.resetSyncState();
      s.sync.requestSync();
      if (!mounted) return;
      showSnack(context, '연결되었습니다. 동기화를 시작합니다.');
      Navigator.of(context).pop(true);
    } catch (e) {
      if (mounted) setState(() => _error = describeConnectError(e));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  bool _sameTarget() {
    try {
      return s.account.sameTarget(_url.text, _user.text);
    } on FormatException {
      return false;
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Scaffold(
      appBar: AppBar(title: const Text('서버 연결')),
      body: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 560),
          child: ListView(
            padding: const EdgeInsets.fromLTRB(20, 8, 20, 32),
            children: [
              Text('메모를 동기화할 WebDAV 저장소를 고르세요. 모든 기기에 같은 정보를 넣으면 됩니다.',
                  style: theme.textTheme.bodyMedium),
              const SizedBox(height: 16),
              Wrap(
                spacing: 8,
                children: [
                  for (final p in davPresets)
                    ChoiceChip(label: Text(p.name), selected: _preset == p, onSelected: _busy ? null : (_) => _choose(p)),
                ],
              ),
              const SizedBox(height: 8),
              Text(_preset.help, style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant)),
              const SizedBox(height: 16),
              TextField(
                controller: _url,
                enabled: !_busy,
                keyboardType: TextInputType.url,
                autocorrect: false,
                decoration: const InputDecoration(labelText: 'WebDAV 주소', border: OutlineInputBorder()),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: _user,
                enabled: !_busy,
                keyboardType: TextInputType.emailAddress,
                autocorrect: false,
                decoration: InputDecoration(
                    labelText: '아이디', hintText: _preset.userHint, border: const OutlineInputBorder()),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: _password,
                enabled: !_busy,
                obscureText: !_showPassword,
                autocorrect: false,
                enableSuggestions: false,
                onSubmitted: (_) => _connect(),
                decoration: InputDecoration(
                  labelText: '앱 비밀번호',
                  helperText: '계정 로그인 비밀번호가 아니라, 서비스에서 따로 만든 앱 비밀번호를 넣으세요.',
                  helperMaxLines: 2,
                  border: const OutlineInputBorder(),
                  suffixIcon: IconButton(
                    tooltip: _showPassword ? '숨기기' : '보기',
                    icon: Icon(_showPassword ? Icons.visibility_off : Icons.visibility),
                    onPressed: () => setState(() => _showPassword = !_showPassword),
                  ),
                ),
              ),
              if (_error != null) ...[
                const SizedBox(height: 12),
                Text(_error!, style: TextStyle(color: theme.colorScheme.error)),
              ],
              const SizedBox(height: 20),
              FilledButton.icon(
                onPressed: _busy ? null : _connect,
                icon: _busy
                    ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))
                    : const Icon(Icons.link),
                label: Text(_busy ? '확인하는 중…' : '연결'),
              ),
              const SizedBox(height: 16),
              Text('서버에는 memo-sync 폴더가 만들어지고, 메모와 첨부는 그 안에만 저장됩니다. '
                  '연결 정보는 이 기기의 앱 전용 폴더에 저장됩니다.',
                  style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant)),
            ],
          ),
        ),
      ),
    );
  }
}
