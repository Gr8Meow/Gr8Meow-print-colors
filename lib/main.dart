import 'dart:math';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:image/image.dart' as img;
import 'package:shared_preferences/shared_preferences.dart';

void main() => runApp(const PrintColorsApp());

// ───────────────────────── Color extraction (k-means) ─────────────────────────

class Swatch {
  final int r, g, b;
  final double share; // 0..1
  Swatch(this.r, this.g, this.b, this.share);

  Color get color => Color.fromARGB(255, r, g, b);
  String get hex =>
      '#${r.toRadixString(16).padLeft(2, '0')}${g.toRadixString(16).padLeft(2, '0')}${b.toRadixString(16).padLeft(2, '0')}'
          .toUpperCase();

  /// CMYK in percent (0..100)
  List<double> get cmyk {
    final rr = r / 255, gg = g / 255, bb = b / 255;
    final k = 1 - max(rr, max(gg, bb));
    if (k >= 1) return [0, 0, 0, 100];
    final c = (1 - rr - k) / (1 - k);
    final m = (1 - gg - k) / (1 - k);
    final y = (1 - bb - k) / (1 - k);
    return [c * 100, m * 100, y * 100, k * 100];
  }
}

double _d2(List<double> a, List<double> b) {
  final x = a[0] - b[0], y = a[1] - b[1], z = a[2] - b[2];
  return x * x + y * y + z * z;
}

/// Runs in an isolate. Returns [r, g, b, share] per cluster, biggest first.
List<List<double>> extractColors(Map<String, dynamic> args) {
  final bytes = args['bytes'] as Uint8List;
  final k = args['k'] as int;

  var image = img.decodeImage(bytes);
  if (image == null) return [];
  if (image.width > 120) image = img.copyResize(image, width: 120);

  final px = <List<double>>[];
  for (final p in image) {
    if (p.a < 128) continue;
    px.add([p.r.toDouble(), p.g.toDouble(), p.b.toDouble()]);
  }
  if (px.isEmpty) return [];

  // k-means++ init
  final rnd = Random(7);
  final cents = <List<double>>[List.of(px[rnd.nextInt(px.length)])];
  while (cents.length < k) {
    final d = px.map((p) => cents.map((c) => _d2(p, c)).reduce(min)).toList();
    final sum = d.fold<double>(0, (s, e) => s + e);
    if (sum == 0) break;
    var t = rnd.nextDouble() * sum;
    var i = 0;
    for (; i < d.length - 1; i++) {
      t -= d[i];
      if (t <= 0) break;
    }
    cents.add(List.of(px[i]));
  }

  final assign = List<int>.filled(px.length, 0);
  for (var it = 0; it < 12; it++) {
    for (var i = 0; i < px.length; i++) {
      var best = 0;
      var bd = double.infinity;
      for (var c = 0; c < cents.length; c++) {
        final d = _d2(px[i], cents[c]);
        if (d < bd) {
          bd = d;
          best = c;
        }
      }
      assign[i] = best;
    }
    final sums = List.generate(cents.length, (_) => [0.0, 0.0, 0.0, 0.0]);
    for (var i = 0; i < px.length; i++) {
      final s = sums[assign[i]];
      s[0] += px[i][0];
      s[1] += px[i][1];
      s[2] += px[i][2];
      s[3] += 1;
    }
    for (var c = 0; c < cents.length; c++) {
      if (sums[c][3] > 0) {
        cents[c] = [sums[c][0] / sums[c][3], sums[c][1] / sums[c][3], sums[c][2] / sums[c][3]];
      }
    }
  }

  final counts = List<int>.filled(cents.length, 0);
  for (final a in assign) {
    counts[a]++;
  }
  final out = <List<double>>[];
  for (var c = 0; c < cents.length; c++) {
    if (counts[c] == 0) continue;
    out.add([cents[c][0], cents[c][1], cents[c][2], counts[c] / px.length]);
  }
  out.sort((a, b) => b[3].compareTo(a[3]));
  return out;
}

// ───────────────────────── Themes (Gr8Meow style) ─────────────────────────

class MeowTheme {
  final String name;
  final Brightness brightness;
  final Color bg, card, text, sub, border, accent, onAccent;
  const MeowTheme(this.name, this.brightness, this.bg, this.card, this.text,
      this.sub, this.border, this.accent, this.onAccent);

  ThemeData get data {
    final scheme = ColorScheme(
      brightness: brightness,
      primary: accent,
      onPrimary: onAccent,
      secondary: accent,
      onSecondary: onAccent,
      error: const Color(0xFFE5484D),
      onError: Colors.white,
      surface: bg,
      onSurface: text,
    );
    return ThemeData(
      useMaterial3: true,
      brightness: brightness,
      colorScheme: scheme,
      scaffoldBackgroundColor: bg,
      appBarTheme: AppBarTheme(
        backgroundColor: bg,
        foregroundColor: text,
        elevation: 0,
        scrolledUnderElevation: 0,
      ),
      sliderTheme: SliderThemeData(
        activeTrackColor: accent,
        thumbColor: accent,
        inactiveTrackColor: border,
        valueIndicatorColor: accent,
        valueIndicatorTextStyle: TextStyle(color: onAccent),
      ),
      snackBarTheme: SnackBarThemeData(
        backgroundColor: card,
        contentTextStyle: TextStyle(color: text),
        behavior: SnackBarBehavior.floating,
      ),
      segmentedButtonTheme: SegmentedButtonThemeData(
        style: ButtonStyle(
          side: WidgetStatePropertyAll(BorderSide(color: border)),
          backgroundColor: WidgetStateProperty.resolveWith(
              (s) => s.contains(WidgetState.selected) ? accent : Colors.transparent),
          foregroundColor: WidgetStateProperty.resolveWith(
              (s) => s.contains(WidgetState.selected) ? onAccent : text),
        ),
      ),
    );
  }
}

const kThemes = <MeowTheme>[
  MeowTheme('Mint', Brightness.dark, Color(0xFF0E1A18), Color(0xFF162724),
      Colors.white, Color(0xFFA7BDB8), Color(0xFF244039), Color(0xFF4DF0C0), Colors.black),
  MeowTheme('Black', Brightness.dark, Color(0xFF000000), Color(0xFF111111),
      Colors.white, Color(0xFF9A9A9A), Color(0xFF2A2A2A), Colors.white, Colors.black),
  MeowTheme('White', Brightness.light, Color(0xFFFFFFFF), Color(0xFFF2F2F2),
      Colors.black, Color(0xFF666666), Color(0xFFDDDDDD), Colors.black, Colors.white),
];

// ───────────────────────── UI ─────────────────────────

class PrintColorsApp extends StatefulWidget {
  const PrintColorsApp({super.key});
  @override
  State<PrintColorsApp> createState() => _PrintColorsAppState();
}

class _PrintColorsAppState extends State<PrintColorsApp> {
  int _i = 0;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final p = await SharedPreferences.getInstance();
      final v = p.getInt('theme') ?? 0;
      if (mounted) setState(() => _i = v.clamp(0, kThemes.length - 1));
    } catch (_) {}
  }

  Future<void> _set(int i) async {
    setState(() => _i = i);
    try {
      final p = await SharedPreferences.getInstance();
      await p.setInt('theme', i);
    } catch (_) {}
  }

  @override
  Widget build(BuildContext context) {
    final t = kThemes[_i];
    return MaterialApp(
      title: 'Print Colors',
      debugShowCheckedModeBanner: false,
      theme: t.data,
      home: HomePage(theme: t, index: _i, onTheme: _set),
    );
  }
}

class HomePage extends StatefulWidget {
  final MeowTheme theme;
  final int index;
  final ValueChanged<int> onTheme;
  const HomePage({super.key, required this.theme, required this.index, required this.onTheme});
  @override
  State<HomePage> createState() => _HomePageState();
}

class _HomePageState extends State<HomePage> {
  Uint8List? _bytes;
  String? _name;
  List<Swatch> _swatches = [];
  int _k = 6;
  bool _busy = false;
  int _mode = 0; // 0 = palette, 1 = CMYK print

  MeowTheme get t => widget.theme;

  Future<void> _pick() async {
    final res = await FilePicker.platform.pickFiles(type: FileType.image, withData: true);
    if (res == null || res.files.single.bytes == null) return;
    _bytes = res.files.single.bytes;
    _name = res.files.single.name;
    await _analyze();
  }

  Future<void> _analyze() async {
    if (_bytes == null) return;
    setState(() => _busy = true);
    final raw = await compute(extractColors, {'bytes': _bytes!, 'k': _k});
    if (!mounted) return;
    setState(() {
      _swatches = raw.map((e) => Swatch(e[0].round(), e[1].round(), e[2].round(), e[3])).toList();
      _busy = false;
    });
  }

  void _copy(String text) {
    Clipboard.setData(ClipboardData(text: text));
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text('Copied $text'), duration: const Duration(seconds: 1)));
  }

  Widget _themeDots() {
    return Row(children: [
      for (var i = 0; i < kThemes.length; i++)
        Tooltip(
          message: kThemes[i].name,
          child: GestureDetector(
            onTap: () => widget.onTheme(i),
            child: Container(
              width: 26,
              height: 26,
              margin: const EdgeInsets.only(right: 8),
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: kThemes[i].bg,
                border: Border.all(
                  color: i == widget.index ? t.accent : t.border,
                  width: i == widget.index ? 3 : 1.5,
                ),
              ),
              child: Center(
                child: Container(
                  width: 10,
                  height: 10,
                  decoration: BoxDecoration(shape: BoxShape.circle, color: kThemes[i].accent),
                ),
              ),
            ),
          ),
        ),
    ]);
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('Print Colors', style: TextStyle(fontWeight: FontWeight.w800)),
        actions: [_themeDots()],
      ),
      body: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 720),
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                FilledButton.icon(
                  style: FilledButton.styleFrom(
                    padding: const EdgeInsets.symmetric(vertical: 16),
                    shape: const StadiumBorder(),
                  ),
                  onPressed: _busy ? null : _pick,
                  icon: const Icon(Icons.add_photo_alternate_outlined),
                  label: Text(_name == null ? 'Upload photo' : 'Change photo  ($_name)',
                      overflow: TextOverflow.ellipsis),
                ),
                const SizedBox(height: 12),
                Row(children: [
                  Text('Colors', style: TextStyle(color: t.sub)),
                  Expanded(
                    child: Slider(
                      value: _k.toDouble(),
                      min: 2,
                      max: 12,
                      divisions: 10,
                      label: '$_k',
                      onChanged: (v) => setState(() => _k = v.round()),
                      onChangeEnd: (_) => _analyze(),
                    ),
                  ),
                  Text('$_k'),
                ]),
                SegmentedButton<int>(
                  showSelectedIcon: false,
                  segments: const [
                    ButtonSegment(value: 0, label: Text('Palette'), icon: Icon(Icons.palette_outlined)),
                    ButtonSegment(value: 1, label: Text('Print (CMYK)'), icon: Icon(Icons.print_outlined)),
                  ],
                  selected: {_mode},
                  onSelectionChanged: (s) => setState(() => _mode = s.first),
                ),
                const SizedBox(height: 12),
                Expanded(child: _body()),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _body() {
    if (_busy) return Center(child: CircularProgressIndicator(color: t.accent));
    if (_swatches.isEmpty) {
      return Center(
        child: Text('Upload a photo to see the colors needed to print it.',
            style: TextStyle(color: t.sub), textAlign: TextAlign.center),
      );
    }
    return _mode == 0 ? _palette() : _print();
  }

  // Option A: main colors of the photo
  Widget _palette() {
    return Column(children: [
      ClipRRect(
        borderRadius: BorderRadius.circular(18),
        child: SizedBox(
          height: 52,
          child: Row(children: [
            for (final s in _swatches)
              Expanded(flex: max(1, (s.share * 1000).round()), child: Container(color: s.color)),
          ]),
        ),
      ),
      const SizedBox(height: 12),
      Expanded(
        child: ListView.separated(
          itemCount: _swatches.length,
          separatorBuilder: (_, __) => const SizedBox(height: 8),
          itemBuilder: (_, i) {
            final s = _swatches[i];
            return _tile(s, '${s.hex}   ·   RGB ${s.r}, ${s.g}, ${s.b}', onTap: () => _copy(s.hex));
          },
        ),
      ),
    ]);
  }

  // Option B: CMYK ink amounts
  Widget _print() {
    final tot = [0.0, 0.0, 0.0, 0.0];
    for (final s in _swatches) {
      final c = s.cmyk;
      for (var i = 0; i < 4; i++) {
        tot[i] += c[i] * s.share;
      }
    }
    const names = ['Cyan', 'Magenta', 'Yellow', 'Black'];
    const cols = [Color(0xFF00B7EB), Color(0xFFE6007E), Color(0xFFFFD500), Color(0xFF808080)];

    return Column(children: [
      Container(
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(
          color: t.card,
          borderRadius: BorderRadius.circular(18),
          border: Border.all(color: t.border),
        ),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          const Text('Overall ink usage for this photo', style: TextStyle(fontWeight: FontWeight.w700)),
          const SizedBox(height: 8),
          for (var i = 0; i < 4; i++)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 3),
              child: Row(children: [
                SizedBox(width: 70, child: Text(names[i])),
                Expanded(
                  child: LinearProgressIndicator(
                    value: (tot[i] / 100).clamp(0, 1),
                    minHeight: 10,
                    color: cols[i],
                    backgroundColor: t.border,
                    borderRadius: BorderRadius.circular(6),
                  ),
                ),
                SizedBox(width: 56, child: Text('${tot[i].toStringAsFixed(1)}%', textAlign: TextAlign.end)),
              ]),
            ),
        ]),
      ),
      const SizedBox(height: 8),
      Expanded(
        child: ListView.separated(
          itemCount: _swatches.length,
          separatorBuilder: (_, __) => const SizedBox(height: 8),
          itemBuilder: (_, i) {
            final s = _swatches[i];
            final c = s.cmyk;
            final txt = 'C ${c[0].toStringAsFixed(0)}  M ${c[1].toStringAsFixed(0)}  '
                'Y ${c[2].toStringAsFixed(0)}  K ${c[3].toStringAsFixed(0)}';
            return _tile(s, txt, onTap: () => _copy(txt));
          },
        ),
      ),
    ]);
  }

  Widget _tile(Swatch s, String detail, {required VoidCallback onTap}) {
    return Material(
      color: t.card,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(18),
        side: BorderSide(color: t.border),
      ),
      child: InkWell(
        borderRadius: BorderRadius.circular(18),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.all(10),
          child: Row(children: [
            Container(
              width: 52,
              height: 52,
              decoration: BoxDecoration(
                color: s.color,
                borderRadius: BorderRadius.circular(14),
                border: Border.all(color: t.border),
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text('${(s.share * 100).toStringAsFixed(1)}% of photo',
                    style: const TextStyle(fontWeight: FontWeight.w700)),
                const SizedBox(height: 2),
                Text(detail, style: TextStyle(color: t.sub)),
              ]),
            ),
            Icon(Icons.copy, size: 18, color: t.sub),
          ]),
        ),
      ),
    );
  }
}
