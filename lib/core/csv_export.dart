import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:url_launcher/url_launcher.dart';

import '../widgets/common.dart';

/// RFC 4180 CSV. Cells that could be read as formulas by a spreadsheet (=, +, -, @) are prefixed with an
/// apostrophe so exported customer-supplied text can never execute (CSV injection).
String buildCsv(List<String> header, List<List<Object?>> rows) {
  String cell(Object? v) {
    var s = v == null ? '' : '$v';
    if (s.isNotEmpty && '=+-@\t\r'.contains(s[0]) && num.tryParse(s) == null) s = "'$s";
    if (s.contains(RegExp(r'[",\r\n]'))) s = '"${s.replaceAll('"', '""')}"';
    return s;
  }

  final b = StringBuffer('﻿');   // BOM so Excel reads UTF-8 (Bangla names) correctly
  b.write('${header.map(cell).join(',')}\r\n');
  for (final r in rows) {
    b.write('${r.map(cell).join(',')}\r\n');
  }
  return b.toString();
}

/// Minimal RFC 4180 reader (quoted cells, doubled quotes, CRLF/LF, UTF-8 BOM). Blank lines are skipped.
List<List<String>> parseCsv(String text) {
  final rows = <List<String>>[];
  var row = <String>[];
  final cell = StringBuffer();
  var quoted = false;
  final s = text.startsWith('\uFEFF') ? text.substring(1) : text;
  for (var i = 0; i < s.length; i++) {
    final ch = s[i];
    if (quoted) {
      if (ch == '"') {
        if (i + 1 < s.length && s[i + 1] == '"') {
          cell.write('"');
          i++;
        } else {
          quoted = false;
        }
      } else {
        cell.write(ch);
      }
    } else if (ch == '"') {
      quoted = true;
    } else if (ch == ',') {
      row.add(cell.toString());
      cell.clear();
    } else if (ch == '\n' || ch == '\r') {
      if (ch == '\r' && i + 1 < s.length && s[i + 1] == '\n') i++;
      row.add(cell.toString());
      cell.clear();
      if (row.any((c) => c.trim().isNotEmpty)) rows.add(row);
      row = <String>[];
    } else {
      cell.write(ch);
    }
  }
  row.add(cell.toString());
  if (row.any((c) => c.trim().isNotEmpty)) rows.add(row);
  return rows;
}

/// Turns parsed CSV into maps keyed by the (lower-cased, trimmed) header. Throws on a missing required column.
List<Map<String, String>> csvRecords(List<List<String>> rows, List<String> required) {
  if (rows.isEmpty) throw const FormatException('The list is empty.');
  final header = [for (final h in rows.first) h.trim().toLowerCase()];
  for (final r in required) {
    if (!header.contains(r.toLowerCase())) throw FormatException('Missing column "$r". Use the template.');
  }
  return [
    for (final r in rows.skip(1))
      {for (var i = 0; i < header.length; i++) header[i]: i < r.length ? r[i].trim() : ''},
  ];
}

/// Hands the CSV to the user. There is no file-saving plugin in this app, so the CSV is copied to the clipboard
/// and, where the platform supports it (web), also opened as a downloadable document.
Future<void> deliverCsv(BuildContext context, String filename, String csv, {bool truncated = false}) async {
  await Clipboard.setData(ClipboardData(text: csv));
  var opened = false;
  try {
    opened = await launchUrl(
      Uri.dataFromString(csv, mimeType: 'text/csv', encoding: utf8, parameters: {'filename': filename}),
    );
  } catch (_) {}
  if (!context.mounted) return;
  showAppSnack(
    context,
    '${truncated ? 'First 5000 rows only. ' : ''}CSV ${opened ? 'opened and ' : ''}copied to the clipboard ($filename). Paste it into a spreadsheet.',
  );
}
