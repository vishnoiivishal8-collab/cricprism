// login_screen.dart
// Email + password Sign In / Sign Up with Supabase, plus "Continue as Guest".
// Requires:  supabase_flutter  (add to pubspec.yaml)
// Supabase initialises itself the first time this screen opens, so main.dart
// does not need a Supabase.initialize() call.

import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

// ---- Put your own values here (Supabase dashboard > Project Settings > API) ----
const String SUPABASE_URL = String.fromEnvironment(
  'SUPABASE_URL',
  defaultValue: 'https://YOUR-PROJECT-ID.supabase.co',
);
const String SUPABASE_ANON_KEY = String.fromEnvironment(
  'SUPABASE_ANON_KEY',
  defaultValue: 'YOUR-ANON-PUBLIC-KEY',
);
// -------------------------------------------------------------------------------

/// Called after a successful sign in / sign up with a session, or for a guest.
typedef AuthDone = void Function(String name, String email, bool isGuest);

class SupabaseBoot {
  static bool _done = false;

  static bool get isConfigured =>
      SUPABASE_URL.startsWith('https://') &&
      !SUPABASE_URL.contains('YOUR-PROJECT') &&
      SUPABASE_ANON_KEY.trim().isNotEmpty &&
      !SUPABASE_ANON_KEY.contains('YOUR-ANON');

  /// Safe to call many times.
  static Future<void> ensureInitialized() async {
    if (_done || !isConfigured) return;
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
  static const Color _cyan = Color(0xFF00E5FF);
  static const Color _red = Color(0xFFFF3B30);
  static const Color _green = Color(0xFF30D158);
  static const Color _dim = Color(0xFF8FA3B8);

  final TextEditingController _email = TextEditingController();
  final TextEditingController _password = TextEditingController();
  bool _signUp = false;
  bool _busy = false;
  bool _hidePw = true;
  String _error = '';
  String _info = '';

  @override
  void initState() {
    super.initState();
    _restoreSession();
  }

  @override
  void dispose() {
    _email.dispose();
    _password.dispose();
    super.dispose();
  }

  String _nameFrom(String email) {
    final String raw = email.split('@').first;
    if (raw.isEmpty) return 'Player';
    return raw[0].toUpperCase() + raw.substring(1);
  }

  Future<void> _restoreSession() async {
    try {
      await SupabaseBoot.ensureInitialized();
      final Session? s = SupabaseBoot.client?.auth.currentSession;
      final String? email = s?.user.email;
      if (s != null && email != null && mounted) {
        widget.onAuthenticated(_nameFrom(email), email, false);
      }
    } catch (_) {
      // Offline or misconfigured: the user can still continue as guest.
    }
  }

  Future<void> _submit() async {
    final String email = _email.text.trim().toLowerCase();
    final String pw = _password.text;
    if (!RegExp(r'^[^@\s]+@[^@\s]+\.[^@\s]+$').hasMatch(email)) {
      setState(() {
        _error = 'Enter a valid email address.';
        _info = '';
      });
      return;
    }
    if (pw.length < 6) {
      setState(() {
        _error = 'Password must be at least 6 characters.';
        _info = '';
      });
      return;
    }
    if (!SupabaseBoot.isConfigured) {
      setState(() {
        _error = 'Set SUPABASE_URL and SUPABASE_ANON_KEY in login_screen.dart first.';
        _info = '';
      });
      return;
    }
    setState(() {
      _busy = true;
      _error = '';
      _info = '';
    });
    try {
      await SupabaseBoot.ensureInitialized();
      final GoTrueClient auth = Supabase.instance.client.auth;
      if (_signUp) {
        final AuthResponse r = await auth.signUp(email: email, password: pw);
        if (r.session != null && r.user != null) {
          if (mounted) widget.onAuthenticated(_nameFrom(email), email, false);
        } else if (mounted) {
          setState(() => _info = 'Account created. Check your email to confirm, then Sign In.');
        }
      } else {
        final AuthResponse r = await auth.signInWithPassword(email: email, password: pw);
        if (r.user != null) {
          if (mounted) widget.onAuthenticated(_nameFrom(email), email, false);
        } else if (mounted) {
          setState(() => _error = 'Sign in failed. Please try again.');
        }
      }
    } on AuthException catch (e) {
      if (mounted) setState(() => _error = e.message);
    } catch (_) {
      if (mounted) setState(() => _error = 'Network error. Check your internet connection.');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  InputDecoration _deco(String label, IconData icon, {Widget? suffix}) {
    return InputDecoration(
      labelText: label,
      isDense: true,
      filled: true,
      fillColor: Colors.white.withAlpha(15),
      prefixIcon: Icon(icon, color: _cyan, size: 20),
      suffixIcon: suffix,
      border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
    );
  }

  Widget _brand() {
    return const Column(
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        Icon(Icons.sports_cricket, size: 64, color: _cyan),
        SizedBox(height: 8),
        Text('CRICPRISM',
            style: TextStyle(fontSize: 30, fontWeight: FontWeight.w900, letterSpacing: 4)),
        SizedBox(height: 4),
        Text('Sign in to sync your sessions',
            style: TextStyle(fontSize: 12, color: _dim, letterSpacing: 1)),
      ],
    );
  }

  Widget _form() {
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: const Color(0xCC07101C),
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: _cyan.withAlpha(70)),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          SegmentedButton<bool>(
            segments: const <ButtonSegment<bool>>[
              ButtonSegment<bool>(value: false, label: Text('SIGN IN')),
              ButtonSegment<bool>(value: true, label: Text('SIGN UP')),
            ],
            selected: <bool>{_signUp},
            onSelectionChanged: _busy
                ? null
                : (Set<bool> s) => setState(() {
                      _signUp = s.first;
                      _error = '';
                      _info = '';
                    }),
          ),
          const SizedBox(height: 12),
          TextField(
            controller: _email,
            keyboardType: TextInputType.emailAddress,
            autofillHints: const <String>[AutofillHints.email],
            decoration: _deco('Email', Icons.mail),
          ),
          const SizedBox(height: 10),
          TextField(
            controller: _password,
            obscureText: _hidePw,
            autofillHints: const <String>[AutofillHints.password],
            onSubmitted: (String _) => _busy ? null : _submit(),
            decoration: _deco(
              'Password',
              Icons.lock,
              suffix: IconButton(
                icon: Icon(_hidePw ? Icons.visibility : Icons.visibility_off, size: 20),
                onPressed: () => setState(() => _hidePw = !_hidePw),
              ),
            ),
          ),
          if (_error.isNotEmpty) ...<Widget>[
            const SizedBox(height: 8),
            Text(_error, style: const TextStyle(fontSize: 11.5, color: _red)),
          ],
          if (_info.isNotEmpty) ...<Widget>[
            const SizedBox(height: 8),
            Text(_info, style: const TextStyle(fontSize: 11.5, color: _green)),
          ],
          const SizedBox(height: 12),
          FilledButton(
            onPressed: _busy ? null : _submit,
            child: _busy
                ? const SizedBox(
                    width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))
                : Text(_signUp ? 'CREATE ACCOUNT' : 'SIGN IN',
                    style: const TextStyle(
                        color: Colors.black, fontWeight: FontWeight.w900, letterSpacing: 1)),
          ),
          const SizedBox(height: 8),
          OutlinedButton(
            onPressed: _busy ? null : () => widget.onAuthenticated('Guest', 'guest@local', true),
            child: const Text('CONTINUE AS GUEST'),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      resizeToAvoidBottomInset: true,
      body: Container(
        decoration: const BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
            colors: <Color>[Color(0xFF031109), Color(0xFF06223A)],
          ),
        ),
        child: SafeArea(
          child: Center(
            child: SingleChildScrollView(
              padding: const EdgeInsets.all(16),
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 780),
                child: Row(
                  children: <Widget>[
                    Expanded(flex: 4, child: _brand()),
                    const SizedBox(width: 20),
                    Expanded(flex: 6, child: _form()),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
