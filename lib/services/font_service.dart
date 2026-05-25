import 'dart:io';

class FontService {
  static List<String>? _cache;

  static Future<List<String>> getSystemFonts() async {
    if (_cache != null) return _cache!;
    if (!Platform.isWindows) return _cache = [];
    final result = await Process.run('powershell', [
      '-NoProfile',
      '-Command',
      'Add-Type -AssemblyName System.Drawing; [System.Drawing.Text.InstalledFontCollection]::new().Families.Name',
    ]);
    _cache = (result.stdout as String)
        .split('\n')
        .map((s) => s.trim())
        .where((s) => s.isNotEmpty)
        .toList();
    return _cache!;
  }
}
