import 'dart:io';
import 'dart:typed_data';

/// Writes XMP star rating to JPEG files and creates/updates .xmp sidecars for RAW files.
class ExifRating {
  static const _xmpNs = 'http://ns.adobe.com/xap/1.0/';
  static const _xmpMarker = 0xE1;

  static String _buildXmpPacket(int rating) {
    return "<?xpacket begin='\xef\xbb\xbf' id='W5M0MpCehiHzreSzNTczkc9d'?>"
        "<x:xmpmeta xmlns:x='adobe:ns:meta/'>"
        "<rdf:RDF xmlns:rdf='http://www.w3.org/1999/02/22-rdf-syntax-ns#'>"
        "<rdf:Description rdf:about='' xmlns:xmp='http://ns.adobe.com/xap/1.0/'>"
        "<xmp:Rating>$rating</xmp:Rating>"
        "</rdf:Description>"
        "</rdf:RDF>"
        "</x:xmpmeta>"
        "<?xpacket end='w'?>";
  }

  /// Writes [rating] (1–5) to the JPEG file at [path] via XMP APP1 segment.
  static Future<void> writeJpegRating(String path, int rating) async {
    final file = File(path);
    final bytes = await file.readAsBytes();

    if (bytes.length < 2 ||
        bytes[0] != 0xFF ||
        bytes[1] != 0xD8) {
      throw const FormatException('Not a valid JPEG file');
    }

    final xmpPacket = _buildXmpPacket(rating);
    final identifier = '$_xmpNs\x00';
    final identifierBytes = identifier.codeUnits;
    final xmpBytes = xmpPacket.codeUnits;

    // segment total length = 2 (length field) + identifier + xmp payload
    final segmentDataLen = 2 + identifierBytes.length + xmpBytes.length;
    if (segmentDataLen > 65535) throw const FormatException('XMP packet too large');

    final result = BytesBuilder();
    // Write SOI
    result.addByte(0xFF);
    result.addByte(0xD8);

    int i = 2;
    bool inserted = false;

    while (i < bytes.length - 1) {
      if (bytes[i] != 0xFF) break;
      final marker = bytes[i + 1];
      if (marker == 0xD9 || marker == 0xDA) {
        // SOS or EOI — stop segment scanning
        break;
      }
      if (marker == 0x00 || marker == 0xFF) {
        i++;
        continue;
      }

      if (i + 3 >= bytes.length) break;
      final segLen = (bytes[i + 2] << 8) | bytes[i + 3]; // includes 2 len bytes
      final segEnd = i + 2 + segLen;
      if (segEnd > bytes.length) break;

      // Check if this is the XMP APP1 segment
      if (marker == _xmpMarker) {
        final idStart = i + 4;
        final idEnd = idStart + identifierBytes.length;
        if (idEnd <= bytes.length) {
          bool match = true;
          for (int k = 0; k < identifierBytes.length; k++) {
            if (bytes[idStart + k] != identifierBytes[k]) {
              match = false;
              break;
            }
          }
          if (match) {
            // Replace this segment with updated XMP
            _writeXmpSegment(result, identifierBytes, xmpBytes);
            i = segEnd;
            inserted = true;
            continue;
          }
        }
      }

      // Copy segment as-is
      result.add(bytes.sublist(i, segEnd));

      // After copying the first APP1 (EXIF), insert XMP if not yet done
      if (!inserted && marker == _xmpMarker) {
        _writeXmpSegment(result, identifierBytes, xmpBytes);
        inserted = true;
      }

      i = segEnd;
    }

    if (!inserted) {
      _writeXmpSegment(result, identifierBytes, xmpBytes);
    }

    // Append rest of file
    result.add(bytes.sublist(i));

    await file.writeAsBytes(result.toBytes());
  }

  static void _writeXmpSegment(
    BytesBuilder out,
    List<int> identifier,
    List<int> xmpPayload,
  ) {
    final segLen = 2 + identifier.length + xmpPayload.length;
    out.addByte(0xFF);
    out.addByte(_xmpMarker);
    out.addByte((segLen >> 8) & 0xFF);
    out.addByte(segLen & 0xFF);
    out.add(identifier);
    out.add(xmpPayload);
  }

  /// Creates or updates .xmp sidecar for a RAW file (e.g. .arw, .cr2, .nef).
  static Future<void> writeRawSidecarRating(String rawPath, int rating) async {
    final xmpPath = _sidecarPath(rawPath);
    final file = File(xmpPath);
    final xmpPacket = _buildXmpPacket(rating);

    if (await file.exists()) {
      // Update existing sidecar: replace or insert xmp:Rating
      String content = await file.readAsString();
      final ratingTag = RegExp(r'<xmp:Rating>[^<]*</xmp:Rating>');
      if (ratingTag.hasMatch(content)) {
        content = content.replaceAll(ratingTag, '<xmp:Rating>$rating</xmp:Rating>');
      } else {
        // Insert before closing Description tag
        content = content.replaceFirst(
          '</rdf:Description>',
          '<xmp:Rating>$rating</xmp:Rating></rdf:Description>',
        );
      }
      await file.writeAsString(content);
    } else {
      await file.writeAsString(xmpPacket);
    }
  }

  static String _sidecarPath(String rawPath) {
    final dot = rawPath.lastIndexOf('.');
    final base = dot >= 0 ? rawPath.substring(0, dot) : rawPath;
    return '$base.xmp';
  }

  /// Writes rating to [jpegPath] and also to matching ARW/RAW in same folder.
  static Future<void> ratePhoto(String jpegPath, int rating) async {
    await writeJpegRating(jpegPath, rating);

    final dir = File(jpegPath).parent;
    final baseName = _baseName(jpegPath);
    const rawExts = ['.arw', '.ARW', '.cr2', '.CR2', '.nef', '.NEF', '.dng', '.DNG'];

    for (final ext in rawExts) {
      final rawFile = File('${dir.path}${Platform.pathSeparator}$baseName$ext');
      if (await rawFile.exists()) {
        await writeRawSidecarRating(rawFile.path, rating);
      }
    }
  }

  static String _baseName(String path) {
    final name = path.split(Platform.pathSeparator).last;
    final dot = name.lastIndexOf('.');
    return dot >= 0 ? name.substring(0, dot) : name;
  }
}
