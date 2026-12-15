import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

const String SUPABASE_URL = 'https://trmiwjlsxqiidonwkmqu.supabase.co';
const String SUPABASE_ANON_KEY = 'sb_publishable_QutjGKzzWNRRvaldmMtHBQ_MTghgw33';

typedef AuthDone = void Function(String name, String email, bool isGuest);

class SupabaseBoot {
  static bool _done = false;
  static bool get isConfigured => !SUPABASE_URL.contains("YOUR-PROJECT") && !SUPABASE_ANON_KEY.contains("YOUR-ANON");
  static Future<void> ensureInitialized() async {
    if (_done) return;
    await Supabase.initialize(url: SUPABASE_URL, anonKey: SUPABASE_ANON_KEY);
    _done = true;
  }
  static SupabaseClient? get client => _done ? Supabase.instance.client : null;
}

class SupabaseLoginScreen extends StatefulWidget {
  final AuthDone onAuthenticated;
  const SupabaseLoginScreen({super.key, required this.onAuthenticated});
  @override
  State<SupabaseLoginScreen> createState() => _SupabaseLoginScreenState();
}

class _SupabaseLoginScreenState extends State<SupabaseLoginScreen> {
  final _email = TextEditingController();
  final _password = TextEditingController();
  bool _signUp = false, _busy = false, _hidePw = true;
  String _error = '', _info = '';

  @override
  void initState() {
    super.initState();
    _restore();
  }

  Future<void> _restore() async {
    try {
      await SupabaseBoot.ensureInitialized();
      final s = SupabaseBoot.client?.auth.currentSession;
      final email = s?.user.email;
      if (s != null && email != null && mounted) {
        widget.onAuthenticated(email.split('@').first, email, false);
      }
    } catch (_) {}
  }

  Future<void> _submit() async {
    final email = _email.text.trim().toLowerCase();
    final pw = _password.text;
    if (!email.contains('@') || pw.length < 6) {
      setState(() => _error = 'Enter valid email & 6+ char password');
      return;
    }
    setState(() { _busy = true; _error = ''; _info = ''; });
    try {
      await SupabaseBoot.ensureInitialized();
      final auth = Supabase.instance.client.auth;
      if (_signUp) {
        final r = await auth.signUp(email: email, password: pw);
        if (r.session != null && mounted) {
          widget.onAuthenticated(email.split('@').first, email, false);
        } else if (mounted) {
          setState(() => _info = 'Account created! Sign In now.');
        }
      } else {
        final r = await auth.signInWithPassword(email: email, password: pw);
        if (r.user != null && mounted) {
          widget.onAuthenticated(email.split('@').first, email, false);
        }
      }
    } on AuthException catch (e) {
      if (mounted) setState(() => _error = e.message);
    } catch (_) {
      if (mounted) setState(() => _error = 'Network error');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: const Color(0xFF06223A),
      body: Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(20),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            const Icon(Icons.sports_cricket, size: 56, color: Color(0xFF00E5FF)),
            const Text('CRICPRISM', style: TextStyle(fontSize: 26, fontWeight: FontWeight.bold, letterSpacing: 3)),
            const SizedBox(height: 16),
            SegmentedButton<bool>(
              segments: const [ButtonSegment(value: false, label: Text('SIGN IN')), ButtonSegment(value: true, label: Text('SIGN UP'))],
              selected: {_signUp},
              onSelectionChanged: (s) => setState(() { _signUp = s.first; _error = ''; }),
            ),
            const SizedBox(height: 12),
            TextField(controller: _email, decoration: const InputDecoration(labelText: 'Email', border: OutlineInputBorder())),
            const SizedBox(height: 10),
            TextField(
              controller: _password,
              obscureText: _hidePw,
              decoration: InputDecoration(
                labelText: 'Password',
                border: const OutlineInputBorder(),
                suffixIcon: IconButton(icon: Icon(_hidePw ? Icons.visibility : Icons.visibility_off), onPressed: () => setState(() => _hidePw = !_hidePw)),
              ),
            ),
            if (_error.isNotEmpty) Text(_error, style: const TextStyle(color: Colors.redAccent)),
            if (_info.isNotEmpty) Text(_info, style: const TextStyle(color: Colors.greenAccent)),
            const SizedBox(height: 12),
            FilledButton(onPressed: _busy ? null : _submit, child: Text(_signUp ? 'CREATE ACCOUNT' : 'SIGN IN')),
            OutlinedButton(onPressed: () => widget.onAuthenticated('Guest', 'guest@local', true), child: const Text('CONTINUE AS GUEST')),
          ]),
        ),
      ),
    );
  }
}
