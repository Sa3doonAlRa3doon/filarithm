import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:nfc_manager/nfc_manager.dart';
import 'package:nfc_manager/nfc_manager_android.dart';
import 'package:uuid/uuid.dart';

const _server = String.fromEnvironment('AVEONEX_PRIVATE_SERVER_URL');
const _loginStore = FlutterSecureStorage();
const _savedUserKey = 'aveonex_nfc_username';
const _savedPasswordKey = 'aveonex_nfc_password';

class NfcInventoryPage extends StatefulWidget {
  const NfcInventoryPage({super.key});

  @override
  State<NfcInventoryPage> createState() => _NfcInventoryPageState();
}

class _NfcInventoryPageState extends State<NfcInventoryPage> {
  final _username = TextEditingController();
  final _password = TextEditingController();
  final _material = TextEditingController(text: 'PLA');
  final _colour = TextEditingController();
  final _grams = TextEditingController(text: '1000');
  final _change = TextEditingController();
  final _reason = TextEditingController();
  final _client = HttpClient()..connectionTimeout = const Duration(seconds: 5);
  String? _cookie;
  String? _tag;
  Map<String, dynamic>? _spool;
  String _message = 'Connect Tailscale to continue';
  bool _busy = false;
  bool _rememberLogin = true;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _restoreLogin());
  }

  Future<void> _restoreLogin() async {
    if (!Platform.isAndroid || _server.isEmpty) return;
    try {
      final username = await _loginStore.read(key: _savedUserKey);
      final password = await _loginStore.read(key: _savedPasswordKey);
      if (!mounted || username == null || password == null) return;
      _username.text = username;
      await _run(() async {
        await _request('/api/v1/login', {'username': username, 'password': password});
        if (mounted) setState(() => _message = 'Connected to AVEONEX. Scan a color tag.');
      });
    } catch (_) {
      if (mounted) setState(() => _message = 'Saved login unavailable. Sign in again.');
    }
  }

  @override
  void dispose() {
    NfcManager.instance.stopSession().catchError((Object _) {});
    for (final controller in [_username, _password, _material, _colour, _grams, _change, _reason]) {
      controller.dispose();
    }
    _client.close(force: true);
    super.dispose();
  }

  Future<dynamic> _request(String path, Map<String, dynamic> body, {bool retryAfterLogin = true}) async {
    final request = await _client.postUrl(Uri.parse('$_server$path')).timeout(const Duration(seconds: 7));
    final payload = utf8.encode(jsonEncode(body));
    request.headers.contentType = ContentType.json;
    request.contentLength = payload.length;
    request.headers.set('Origin', _server);
    if (_cookie != null) request.headers.set('Cookie', _cookie!);
    request.add(payload);
    final response = await request.close().timeout(const Duration(seconds: 7));
    final content = await utf8.decoder.bind(response).join().timeout(const Duration(seconds: 7));
    final decoded = jsonDecode(content);
    if (response.statusCode == 401 && path != '/api/v1/login') {
      _cookie = null;
      final username = retryAfterLogin ? await _loginStore.read(key: _savedUserKey) : null;
      final password = retryAfterLogin ? await _loginStore.read(key: _savedPasswordKey) : null;
      if (username != null && password != null) {
        await _request('/api/v1/login', {'username': username, 'password': password});
        return _request(path, body, retryAfterLogin: false);
      }
      if (mounted) setState(() {});
    }
    if (response.statusCode >= 400) {
      throw StateError(decoded is Map ? '${decoded['detail'] ?? 'Request failed'}' : 'Request failed');
    }
    if (path == '/api/v1/login') {
      final cookies = response.cookies.where((cookie) => cookie.name == '__Host-aveonex');
      if (cookies.isEmpty) throw StateError('Sign in did not return a session.');
      _cookie = '${cookies.first.name}=${cookies.first.value}';
    }
    return decoded;
  }

  Future<void> _run(Future<void> Function() action) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      await action();
    } on SocketException catch (_) {
      setState(() => _message = 'Connect Tailscale to continue');
    } on HandshakeException catch (_) {
      setState(() => _message = 'Secure connection failed. Check the Pi certificate.');
    } on TimeoutException catch (_) {
      setState(() => _message = 'Connect Tailscale to continue');
    } catch (error) {
      setState(() => _message = error.toString().replaceFirst('Bad state: ', ''));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _signIn() => _run(() async {
    final username = _username.text.trim();
    final password = _password.text;
    await _request('/api/v1/login', {'username': username, 'password': password});
    if (_rememberLogin) {
      await _loginStore.write(key: _savedUserKey, value: username);
      await _loginStore.write(key: _savedPasswordKey, value: password);
    } else {
      await _loginStore.delete(key: _savedUserKey);
      await _loginStore.delete(key: _savedPasswordKey);
    }
    _password.clear();
    setState(() => _message = 'Connected to AVEONEX. Scan a color tag.');
  });

  Future<void> _signOut() => _run(() async {
    try {
      if (_cookie != null) await _request('/api/v1/logout', {});
    } catch (_) {
      // Local sign-out must still work when Tailscale or the Pi is offline.
    } finally {
      await _loginStore.delete(key: _savedUserKey);
      await _loginStore.delete(key: _savedPasswordKey);
      _cookie = null;
      _tag = null;
      _spool = null;
      _password.clear();
      if (mounted) setState(() => _message = 'Signed out. Saved login removed.');
    }
  });

  Future<void> _scan() => _run(() async {
    if (!Platform.isAndroid) throw StateError('NFC scanning requires Android.');
    if (_server.isEmpty) throw StateError('This edition has no private server configured.');
    if (_cookie == null) throw StateError('Sign in to the Pi first.');
    // Confirm the private Pi is reachable before opening a tag session.
    await _request('/api/v1/actions/inventory', {});
    if (await NfcManager.instance.checkAvailability() != NfcAvailability.enabled) {
      throw StateError('Enable NFC on this Android phone.');
    }
    setState(() => _message = 'Hold the phone against a color tag.');
    await NfcManager.instance.startSession(pollingOptions: {NfcPollingOption.iso14443}, onDiscovered: (tag) async {
      await NfcManager.instance.stopSession();
      final id = NfcTagAndroid.from(tag)?.id;
      if (id == null || id.isEmpty) {
        if (mounted) setState(() => _message = 'This tag has no readable Android ID.');
        return;
      }
      final uid = id.map((byte) => byte.toRadixString(16).padLeft(2, '0')).join().toUpperCase();
      if (!mounted) return;
      setState(() { _tag = uid; _spool = null; _message = 'Tag $uid scanned.'; });
      try {
          final spool = await _request('/api/v1/actions/nfc-lookup', {'tag': uid});
          if (mounted) setState(() { _spool = Map<String, dynamic>.from(spool); _message = 'Color ${spool['colour']} loaded.'; });
      } catch (error) {
          if (error.toString().contains('Record not found')) {
            if (mounted) setState(() => _message = 'New tag. Enter its color and save a spool.');
          } else if (mounted) { setState(() => _message = error is SocketException || error is TimeoutException ? 'Connect Tailscale to continue' : error.toString()); }
      }
    });
  });

  Future<void> _register() => _run(() async {
    if (_tag == null) throw StateError('Scan a new tag first.');
    final mass = double.tryParse(_grams.text);
    if (_material.text.trim().isEmpty || _colour.text.trim().isEmpty || mass == null || mass <= 0) {
      throw StateError('Enter material, color and positive grams.');
    }
    final created = await _request('/api/v1/actions/spool-registration', {
      'event_id': const Uuid().v4(), 'tag': _tag, 'material': _material.text.trim(),
      'colour': _colour.text.trim(), 'original_g': mass, 'remaining_g': mass,
    });
    final loaded = await _request('/api/v1/actions/nfc-lookup', {'tag': _tag});
    if (mounted) setState(() { _spool = Map<String, dynamic>.from(loaded); _message = 'Created ${_colour.text.trim()} spool #${created['id']}.'; });
  });

  Future<void> _update() => _run(() async {
    if (_spool == null) throw StateError('Scan a registered color first.');
    final delta = double.tryParse(_change.text);
    if (delta == null || delta == 0 || _reason.text.trim().isEmpty) {
      throw StateError('Enter a nonzero gram change and a reason.');
    }
    await _request('/api/v1/actions/inventory-correction', {
      'event_id': const Uuid().v4(), 'spool_id': _spool!['id'],
      'grams': delta, 'reason': _reason.text.trim(),
    });
    final loaded = await _request('/api/v1/actions/nfc-lookup', {'tag': _tag});
    if (mounted) setState(() { _spool = Map<String, dynamic>.from(loaded); _message = 'Inventory updated.'; _change.clear(); _reason.clear(); });
  });

  @override
  Widget build(BuildContext context) => ListView(padding: const EdgeInsets.all(20), children: [
    Text(_message, style: Theme.of(context).textTheme.titleMedium),
    const SizedBox(height: 12),
    if (_cookie == null) ...[
      TextField(controller: _username, decoration: const InputDecoration(labelText: 'AVEONEX username')),
      TextField(controller: _password, obscureText: true, decoration: const InputDecoration(labelText: 'Password')),
      CheckboxListTile(
        title: const Text('Remember login on this phone'),
        value: _rememberLogin,
        onChanged: _busy ? null : (value) => setState(() => _rememberLogin = value ?? false),
      ),
      FilledButton(onPressed: _busy ? null : _signIn, child: const Text('Connect to Pi')),
    ] else ...[
      OutlinedButton(onPressed: _busy ? null : _signOut, child: const Text('Sign out and forget login')),
      FilledButton.icon(onPressed: _busy ? null : _scan, icon: const Icon(Icons.nfc), label: const Text('Scan NFC color tag')),
      if (_tag != null) Text('Tag ID: $_tag'),
      if (_tag != null && _spool == null) ...[
        TextField(controller: _material, decoration: const InputDecoration(labelText: 'Material (PLA, PETG...)')),
        TextField(controller: _colour, decoration: const InputDecoration(labelText: 'Color name')),
        TextField(controller: _grams, keyboardType: TextInputType.number, decoration: const InputDecoration(labelText: 'Spool grams')),
        FilledButton(onPressed: _busy ? null : _register, child: const Text('Create color spool')),
      ],
      if (_spool != null) ...[
        Text('${_spool!['material']} · ${_spool!['colour']} · ${_spool!['remaining_g']} g remaining'),
        TextField(controller: _change, keyboardType: const TextInputType.numberWithOptions(signed: true, decimal: true), decoration: const InputDecoration(labelText: 'Change grams (+ add / − use)')),
        TextField(controller: _reason, decoration: const InputDecoration(labelText: 'Reason')),
        FilledButton(onPressed: _busy ? null : _update, child: const Text('Update inventory')),
      ],
    ],
  ]);
}
