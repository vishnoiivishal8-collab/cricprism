import 'dart:async';
import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'vision_mixer_cloud.dart';
import 'camera_node_bridge.dart';
import 'clip_upload_queue.dart';

Future<void> showVisionMixerSheet(
  BuildContext context, {
  required VisionMixerCloud mixer,
  required SupabaseClient? client,
  required bool configured,
  required String scoreLine,
  ClipUploadQueue? queue,
  CameraNodeBridge? bridge,
  bool camReady = false,
}) {
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    backgroundColor: const Color(0xFF0A121E),
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(18)),
    ),
    builder: (BuildContext ctx) => FractionallySizedBox(
      heightFactor: 0.90,
      child: _VisionMixerSheet(mixer: mixer, client: client, configured: configured, scoreLine: scoreLine, queue: queue, bridge: bridge, camReady: camReady),
    ),
  );
}

class _VisionMixerSheet extends StatefulWidget {
  final VisionMixerCloud mixer;
  final SupabaseClient? client;
  final bool configured;
  final String scoreLine;
  final ClipUploadQueue? queue;
  final CameraNodeBridge? bridge;
  final bool camReady;
  const _VisionMixerSheet({required this.mixer, required this.client, required this.configured, required this.scoreLine, this.queue, this.bridge, this.camReady = false});
  @override
  State<_VisionMixerSheet> createState() => _VisionMixerSheetState();
}

class _VisionMixerSheetState extends State<_VisionMixerSheet> {
  late MixerRole _role;
  late UploadMode _mode;
  late int _nodeSlot;
  late TextEditingController _roomCtl;
  late TextEditingController _labelCtl;
  final List<String> _logs = <String>[];
  StreamSubscription<String>? _ls;
  StreamSubscription<String>? _bs;
  StreamSubscription<dynamic>? _qs;
  StreamSubscription<Map<String, dynamic>>? _cs;
  Timer? _tick;

  @override
  void initState() {
    super.initState();
    final VisionMixerCloud mx = widget.mixer;
    _role = mx.role;
    _mode = mx.uploadMode;
    _nodeSlot = mx.mySlot;
    _roomCtl = TextEditingController(text: mx.roomCode.isEmpty ? VisionMixerCloud.generateRoomCode() : mx.roomCode);
    _labelCtl = TextEditingController(text: mx.slots[_nodeSlot - 1].label);
    _ls = mx.logs.listen((String m) {
      if (!mounted) return;
      setState(() {
        _logs.insert(0, m);
        if (_logs.length > 6) _logs.removeLast();
      });
    });
    _cs = mx.commands.listen((_) { if (mounted) setState(() {}); });
    _bs = widget.bridge?.logs.listen((String m) {
      if (!mounted) return;
      setState(() {
        _logs.insert(0, m);
        if (_logs.length > 6) _logs.removeLast();
      });
    });
    _qs = widget.queue?.updates.listen((_) { if (mounted) setState(() {}); });
    _tick = Timer.periodic(const Duration(seconds: 3), (_) { if (mounted) setState(() {}); });
  }

  @override
  void dispose() {
    _tick?.cancel(); _ls?.cancel(); _cs?.cancel(); _bs?.cancel(); _qs?.cancel();
    _roomCtl.dispose(); _labelCtl.dispose();
    super.dispose();
  }

  Future<void> _startHost() async {
    await widget.mixer.startHost(client: widget.client, code: _roomCtl.text, mode: _mode);
    if (mounted) setState(() { _roomCtl.text = widget.mixer.roomCode; });
  }

  Future<void> _joinNode() async {
    await widget.mixer.joinNode(client: widget.client, code: _roomCtl.text, slot: _nodeSlot, customLabel: _labelCtl.text);
    if (mounted) setState(() {});
  }

  void _showTimeline() {
    final String jsonTxt = const JsonEncoder.withIndent('  ').convert(widget.mixer.exportTimelineJson());
    showDialog<void>(
      context: context,
      builder: (BuildContext ctx) => AlertDialog(
        backgroundColor: const Color(0xFF0D1522),
        title: const Text('ON-AIR TIMELINE JSON', style: TextStyle(color: Color(0xFF38BDF8), fontSize: 13, fontWeight: FontWeight.w900)),
        content: SizedBox(width: 420, height: 240, child: SingleChildScrollView(child: SelectableText(jsonTxt, style: const TextStyle(color: Colors.white70, fontSize: 10.5)))),
        actions: <Widget>[
          TextButton(onPressed: () { Clipboard.setData(ClipboardData(text: jsonTxt)); Navigator.pop(ctx); }, child: const Text('COPY', style: TextStyle(color: Color(0xFF00E5A0)))),
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('CLOSE', style: TextStyle(color: Colors.white70))),
        ],
      ),
    );
  }

  Future<void> _uploadTimeline() async {
    final ClipUploadQueue? q = widget.queue;
    final VisionMixerCloud mx = widget.mixer;
    if (q == null || widget.client == null || mx.roomCode.isEmpty) {
      if (mounted) setState(() { _logs.insert(0, 'UP JSON: Live Supabase + Room needed'); if (_logs.length > 6) _logs.removeLast(); });
      return;
    }
    final bool ok = await q.uploadTimelineJson(client: widget.client, roomCode: mx.roomCode, timeline: mx.exportTimelineJson());
    if (!mounted) return;
    setState(() {
      _logs.insert(0, ok ? 'Uploaded ${mx.roomCode}/timeline.json' : 'Timeline upload failed');
      if (_logs.length > 6) _logs.removeLast();
    });
  }

  Widget _pill(String txt, Color col, bool on, VoidCallback onTap) => Expanded(
    child: InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(9),
      child: Container(
        padding: const EdgeInsets.symmetric(vertical: 8),
        alignment: Alignment.center,
        decoration: BoxDecoration(color: on ? col.withAlpha(55) : const Color(0xFF121D2E), borderRadius: BorderRadius.circular(9), border: Border.all(color: on ? col : const Color(0xFF23364F))),
        child: Text(txt, style: TextStyle(color: on ? col : Colors.white60, fontSize: 11, fontWeight: FontWeight.w800)),
      ),
    ),
  );

  @override
  Widget build(BuildContext context) {
    final VisionMixerCloud mx = widget.mixer;
    final int now = DateTime.now().millisecondsSinceEpoch;
    final bool live = mx.connected;
    final String badge = live ? 'LIVE' : (widget.configured ? 'OFFLINE' : 'DEMO');
    final Color bCol = live ? const Color(0xFF00E5A0) : const Color(0xFFF59E0B);

    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
        child: Column(children: <Widget>[
          Row(children: <Widget>[
            const Icon(Icons.grid_view, color: Color(0xFFF59E0B), size: 18),
            const SizedBox(width: 6),
            const Text('IPL VISION MIXER', style: TextStyle(color: Colors.white, fontSize: 13.5, fontWeight: FontWeight.w900)),
            const SizedBox(width: 8),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
              decoration: BoxDecoration(color: bCol.withAlpha(45), borderRadius: BorderRadius.circular(6), border: Border.all(color: bCol)),
              child: Text(badge, style: TextStyle(color: bCol, fontSize: 9.5, fontWeight: FontWeight.w900)),
            ),
            const Spacer(),
            IconButton(onPressed: () => Navigator.pop(context), icon: const Icon(Icons.close, color: Colors.white70, size: 20), padding: EdgeInsets.zero, constraints: const BoxConstraints()),
          ]),
          const SizedBox(height: 8),
          Row(children: <Widget>[
            _pill('HOST OPERATOR (CAM OFF)', const Color(0xFF38BDF8), _role == MixerRole.hostOperator, () => setState(() => _role = MixerRole.hostOperator)),
            const SizedBox(width: 8),
            _pill('CAMERA NODE', const Color(0xFFC084FC), _role == MixerRole.cameraNode, () => setState(() => _role = MixerRole.cameraNode)),
          ]),
          const SizedBox(height: 8),
          Row(children: <Widget>[
            Expanded(
              child: TextField(
                controller: _roomCtl,
                style: const TextStyle(color: Colors.white, fontSize: 12.5, fontWeight: FontWeight.w800),
                decoration: InputDecoration(
                  isDense: true, labelText: 'ROOM CODE', labelStyle: const TextStyle(color: Colors.white54, fontSize: 10),
                  filled: true, fillColor: const Color(0xFF121D2E),
                  border: OutlineInputBorder(borderRadius: BorderRadius.circular(9), borderSide: const BorderSide(color: Color(0xFF23364F))),
                ),
              ),
            ),
            const SizedBox(width: 8),
            ElevatedButton(
              style: ElevatedButton.styleFrom(backgroundColor: const Color(0xFF00E5A0), foregroundColor: Colors.black, padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 11)),
              onPressed: _role == MixerRole.hostOperator ? _startHost : _joinNode,
              child: Text(_role == MixerRole.hostOperator ? 'START' : 'JOIN', style: const TextStyle(fontWeight: FontWeight.w900, fontSize: 11.5)),
            ),
          ]),
          if (!widget.configured)
            const Padding(
              padding: EdgeInsets.only(top: 5),
              child: Align(alignment: Alignment.centerLeft, child: Text('Note: Supabase keys placeholder hain — offline UI test mode active.', style: TextStyle(color: Color(0xFFF59E0B), fontSize: 10))),
            ),
          const SizedBox(height: 8),
          Expanded(child: SingleChildScrollView(child: _role == MixerRole.hostOperator ? _hostBody(mx, now) : _nodeBody(mx))),
          Container(
            width: double.infinity,
            margin: const EdgeInsets.only(top: 8),
            padding: const EdgeInsets.all(8),
            decoration: BoxDecoration(color: const Color(0xFF0F1A2B), borderRadius: BorderRadius.circular(9), border: Border.all(color: const Color(0xFF1E304A))),
            child: Text(_logs.isEmpty ? 'Logs yahan dikhenge — CAM buttons tap karke switch test karein.' : _logs.take(3).join('\n'),
                style: const TextStyle(color: Colors.white70, fontSize: 10, height: 1.35)),
          ),
        ]),
      ),
    );
  }

  Widget _hostBody(VisionMixerCloud mx, int now) {
    final MixerCamSlot act = mx.slots[mx.activeCam - 1];
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: <Widget>[
      Container(
        width: double.infinity, padding: const EdgeInsets.all(10),
        decoration: BoxDecoration(color: const Color(0xFF141D2E), borderRadius: BorderRadius.circular(12), border: Border.all(color: const Color(0xFFFF4D4F), width: 1.3)),
        child: Row(children: <Widget>[
          Container(padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 3), decoration: BoxDecoration(color: const Color(0xFFFF4D4F), borderRadius: BorderRadius.circular(5)),
              child: const Text('ON AIR', style: TextStyle(color: Colors.white, fontSize: 9.5, fontWeight: FontWeight.w900))),
          const SizedBox(width: 8),
          Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: <Widget>[
            Text('CAM ${act.slot} · ${act.label}', style: const TextStyle(color: Colors.white, fontSize: 13.5, fontWeight: FontWeight.w900)),
            Text('${widget.scoreLine} • ${mx.allRecording ? "REC TEMP CACHE" : "STANDBY"}', style: const TextStyle(color: Colors.white70, fontSize: 10)),
          ])),
          Column(mainAxisSize: MainAxisSize.min, children: <Widget>[
            TextButton(style: TextButton.styleFrom(padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2), minimumSize: Size.zero, tapTargetSize: MaterialTapTargetSize.shrinkWrap),
              onPressed: _showTimeline, child: Text('JSON (${mx.timeline.length})', style: const TextStyle(color: Color(0xFF38BDF8), fontSize: 10, fontWeight: FontWeight.w800))),
            TextButton(style: TextButton.styleFrom(padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2), minimumSize: Size.zero, tapTargetSize: MaterialTapTargetSize.shrinkWrap),
              onPressed: _uploadTimeline, child: const Text('UP JSON', style: TextStyle(color: Color(0xFF00E5A0), fontSize: 9.5, fontWeight: FontWeight.w900))),
          ]),
        ]),
      ),
      const SizedBox(height: 8),
      Row(children: <Widget>[
        _pill('MODE B: SMART LOW-DATA', const Color(0xFF00E5A0), _mode == UploadMode.smartLowData, () => setState(() { _mode = UploadMode.smartLowData; mx.uploadMode = _mode; })),
        const SizedBox(width: 6),
        _pill('MODE A: ALL CAMS', const Color(0xFFF59E0B), _mode == UploadMode.allClips, () => setState(() { _mode = UploadMode.allClips; mx.uploadMode = _mode; })),
      ]),
      const SizedBox(height: 8),
      GridView.count(
        crossAxisCount: 2, shrinkWrap: true, physics: const NeverScrollableScrollPhysics(),
        childAspectRatio: 2.75, crossAxisSpacing: 7, mainAxisSpacing: 7,
        children: mx.slots.map((MixerCamSlot s) {
          final bool fresh = s.isFresh(now);
          final Color br = s.onAir ? const Color(0xFFFF4D4F) : (fresh ? const Color(0xFF00E5A0) : const Color(0xFF23364F));
          return InkWell(
            onTap: () async { await mx.switchCam(s.slot); if (mounted) setState(() {}); },
            borderRadius: BorderRadius.circular(10),
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
              decoration: BoxDecoration(color: s.onAir ? const Color(0xFF3B151D) : const Color(0xFF121D2E), borderRadius: BorderRadius.circular(10), border: Border.all(color: br, width: s.onAir ? 1.6 : 1)),
              child: Row(children: <Widget>[
                Icon(Icons.circle, size: 8, color: s.onAir ? const Color(0xFFFF4D4F) : (fresh ? const Color(0xFF00E5A0) : Colors.white24)),
                const SizedBox(width: 7),
                Expanded(child: Column(mainAxisAlignment: MainAxisAlignment.center, crossAxisAlignment: CrossAxisAlignment.start, children: <Widget>[
                  Text('CAM ${s.slot}', style: TextStyle(color: s.onAir ? const Color(0xFFFFB4B5) : Colors.white70, fontSize: 10, fontWeight: FontWeight.w800)),
                  Text(s.label, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(color: Colors.white, fontSize: 11.5, fontWeight: FontWeight.w900)),
                ])),
                if (s.recording) const Text('REC', style: TextStyle(color: Color(0xFFFF4D4F), fontSize: 8.5, fontWeight: FontWeight.w900)),
              ]),
            ),
          );
        }).toList(),
      ),
      const SizedBox(height: 8),
      Row(children: <Widget>[
        Expanded(child: ElevatedButton.icon(
          style: ElevatedButton.styleFrom(backgroundColor: mx.allRecording ? const Color(0xFFFF4D4F) : const Color(0xFF1A2942), foregroundColor: Colors.white),
          onPressed: () async { await mx.setRecordingAll(!mx.allRecording); if (mounted) setState(() {}); },
          icon: Icon(mx.allRecording ? Icons.stop : Icons.fiber_manual_record, size: 16),
          label: Text(mx.allRecording ? 'STOP ALL' : 'REC ALL', style: const TextStyle(fontWeight: FontWeight.w900, fontSize: 11.5)),
        )),
        const SizedBox(width: 8),
        OutlinedButton(
          style: OutlinedButton.styleFrom(side: BorderSide(color: mx.scoreOverlay ? const Color(0xFF38BDF8) : Colors.white24)),
          onPressed: () => setState(() => mx.scoreOverlay = !mx.scoreOverlay),
          child: Text(mx.scoreOverlay ? 'HUD ON' : 'HUD OFF', style: TextStyle(color: mx.scoreOverlay ? const Color(0xFF38BDF8) : Colors.white54, fontSize: 11, fontWeight: FontWeight.w800)),
        ),
      ]),
      const SizedBox(height: 8),
      const Text('MARK BALL (Mode B: 4/6/W/DRS = ALL, normal = ON AIR only)', style: TextStyle(color: Colors.white60, fontSize: 10, fontWeight: FontWeight.w700)),
      const SizedBox(height: 5),
      Wrap(spacing: 6, runSpacing: 6, children: <String>['0/1', '2/3', '4', '6', 'W', 'DRS'].map((String t) {
        final bool big = t == '4' || t == '6' || t == 'W' || t == 'DRS';
        return ActionChip(
          backgroundColor: big ? const Color(0xFF2B1C3D) : const Color(0xFF132033),
          side: BorderSide(color: big ? const Color(0xFFC084FC) : const Color(0xFF2E4463)),
          label: Text(t, style: TextStyle(color: big ? const Color(0xFFE9D5FF) : Colors.white, fontSize: 11, fontWeight: FontWeight.w800)),
          onPressed: () async { await mx.markBall(t); if (mounted) setState(() {}); },
        );
      }).toList()),
    ]);
  }

  Widget _nodeBody(VisionMixerCloud mx) {
    final MixerCamSlot me = mx.slots[_nodeSlot - 1];
    final String st = me.onAir ? 'ON AIR (HOST SELECTED)' : (me.recording ? 'RECORDING TO TEMP CACHE' : 'STANDBY');
    final Color sc = me.onAir ? const Color(0xFFFF4D4F) : (me.recording ? const Color(0xFFF59E0B) : const Color(0xFF38BDF8));
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: <Widget>[
      Row(children: <Widget>[
        DropdownButton<int>(
          value: _nodeSlot, dropdownColor: const Color(0xFF132033),
          style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w800),
          items: List<DropdownMenuItem<int>>.generate(10, (int i) => DropdownMenuItem<int>(value: i + 1, child: Text('CAM ${i + 1}'))),
          onChanged: (int? v) { if (v != null) setState(() { _nodeSlot = v; _labelCtl.text = mx.slots[v - 1].label; }); },
        ),
        const SizedBox(width: 10),
        Expanded(child: TextField(
          controller: _labelCtl, style: const TextStyle(color: Colors.white, fontSize: 12.5, fontWeight: FontWeight.w800),
          decoration: InputDecoration(isDense: true, labelText: 'ANGLE LABEL', labelStyle: const TextStyle(color: Colors.white54, fontSize: 10),
              filled: true, fillColor: const Color(0xFF121D2E), border: OutlineInputBorder(borderRadius: BorderRadius.circular(9))),
        )),
      ]),
      const SizedBox(height: 12),
      Container(
        width: double.infinity, padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(color: const Color(0xFF121D2E), borderRadius: BorderRadius.circular(12), border: Border.all(color: sc, width: 1.4)),
        child: Column(children: <Widget>[
          Text('CAM $_nodeSlot · ${_labelCtl.text.toUpperCase()}', style: const TextStyle(color: Colors.white, fontSize: 15, fontWeight: FontWeight.w900)),
          const SizedBox(height: 4),
          Text(st, style: TextStyle(color: sc, fontSize: 11.5, fontWeight: FontWeight.w900)),
          const SizedBox(height: 8),
          Text('Uploaded: ${widget.queue?.uploadedCount ?? me.uploadedClips}  •  Skipped: ${widget.queue?.skippedCount ?? me.skippedClips}  •  Del: ${widget.queue?.deletedLocalCount ?? 0}', style: const TextStyle(color: Colors.white70, fontSize: 11)),
          const SizedBox(height: 6),
          Text('Saved: ${((widget.queue?.savedBytes ?? 0) / 1024).toStringAsFixed(0)} KB  •  Failed: ${widget.queue?.failedCount ?? 0}  •  Cam: ${widget.camReady ? "READY" : "OPEN RADAR/CAM"}',
            textAlign: TextAlign.center, style: TextStyle(color: widget.camReady ? const Color(0xFF00E5A0) : const Color(0xFFF59E0B), fontSize: 10, fontWeight: FontWeight.w700)),
        ]),
      ),
    ]);
  }
}
