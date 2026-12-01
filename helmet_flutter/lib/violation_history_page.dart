import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;

import 'api_config.dart';

enum DeleteInteractionVariant { confirmationDialog, snackbarUndo }

class ViolationHistoryPage extends StatefulWidget {
  const ViolationHistoryPage({super.key});

  @override
  State<ViolationHistoryPage> createState() => _ViolationHistoryPageState();
}

class _ViolationHistoryPageState extends State<ViolationHistoryPage> {
  List<Map<String, dynamic>> _records = const [];
  bool _isLoading = true;
  String? _error;
  DeleteInteractionVariant _variant =
      DeleteInteractionVariant.confirmationDialog;
  final Set<String> _pendingRecordIds = {};

  @override
  void initState() {
    super.initState();
    _loadRecords();
  }

  Future<void> _loadRecords() async {
    setState(() {
      _isLoading = true;
      _error = null;
    });

    try {
      _ensureApiConfigured();
      final response = await http.get(
        Uri.parse(
          '${apiBaseUrl.replaceFirst(RegExp(r'/+$'), '')}'
          '/api/helmet-violations?limit=100',
        ),
        headers: {'X-API-Key': apiKey},
      ).timeout(const Duration(seconds: 20));
      if (response.statusCode != 200) {
        throw HistoryHttpException(
          'Server mengembalikan ${response.statusCode}: ${response.body}',
        );
      }

      final decoded = jsonDecode(response.body);
      if (decoded is! Map<String, dynamic> || decoded['items'] is! List) {
        throw const FormatException('Format data riwayat tidak valid.');
      }
      final records = (decoded['items'] as List)
          .whereType<Map>()
          .map((item) => Map<String, dynamic>.from(item))
          .toList();
      if (mounted) setState(() => _records = records);
    } catch (error) {
      if (mounted) setState(() => _error = error.toString());
    } finally {
      if (mounted) setState(() => _isLoading = false);
    }
  }

  void _ensureApiConfigured() {
    if (apiBaseUrl.contains('YOUR-API-HOST')) {
      throw StateError('Atur API_BASE_URL sebelum melihat data pelanggaran.');
    }
    if (apiKey.isEmpty) {
      throw StateError('API_KEY belum dikonfigurasi untuk aplikasi.');
    }
  }

  Future<void> _deleteRecord(Map<String, dynamic> record) async {
    final id = record['id']?.toString() ?? '';
    if (id.isEmpty || _pendingRecordIds.contains(id)) return;
    final selectedVariant = _variant;

    if (selectedVariant == DeleteInteractionVariant.confirmationDialog) {
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: const Text('Hapus data pelanggaran?'),
          content: const Text(
            'Data ini akan dihapus dari riwayat yang tersimpan.',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(context).pop(false),
              child: const Text('Batal'),
            ),
            FilledButton(
              onPressed: () => Navigator.of(context).pop(true),
              child: const Text('Hapus'),
            ),
          ],
        ),
      );
      if (confirmed != true) return;
    }

    setState(() => _pendingRecordIds.add(id));
    try {
      await _sendDeleteRequest(id);
      if (!mounted) return;
      setState(() => _records.removeWhere((item) => item['id'] == id));

      final messenger = ScaffoldMessenger.of(context)..hideCurrentSnackBar();
      messenger.showSnackBar(
        selectedVariant == DeleteInteractionVariant.snackbarUndo
            ? SnackBar(
                content: const Text('Data dihapus dari riwayat.'),
                duration: const Duration(seconds: 5),
                action: SnackBarAction(
                  label: 'Undo',
                  onPressed: () => _restoreRecord(record),
                ),
              )
            : const SnackBar(content: Text('Data berhasil dihapus.')),
      );
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context)
          ..hideCurrentSnackBar()
          ..showSnackBar(
            SnackBar(content: Text('Gagal menghapus data: $error')),
          );
      }
    } finally {
      if (mounted) setState(() => _pendingRecordIds.remove(id));
    }
  }

  Future<void> _sendDeleteRequest(String id) async {
    _ensureApiConfigured();
    final baseUrl = apiBaseUrl.replaceFirst(RegExp(r'/+$'), '');
    final response = await http.delete(
      Uri.parse('$baseUrl/api/helmet-violations/$id'),
      headers: {'X-API-Key': apiKey},
    ).timeout(const Duration(seconds: 20));
    if (response.statusCode != 200) {
      throw HistoryHttpException(
        'Server mengembalikan ${response.statusCode}: ${response.body}',
      );
    }
  }

  Future<void> _restoreRecord(Map<String, dynamic> record) async {
    final id = record['id']?.toString() ?? '';
    if (id.isEmpty || _pendingRecordIds.contains(id)) return;

    setState(() => _pendingRecordIds.add(id));
    try {
      _ensureApiConfigured();
      final baseUrl = apiBaseUrl.replaceFirst(RegExp(r'/+$'), '');
      final response = await http.post(
        Uri.parse('$baseUrl/api/helmet-violations/$id/restore'),
        headers: {'X-API-Key': apiKey},
      ).timeout(const Duration(seconds: 20));
      if (response.statusCode != 200) {
        throw HistoryHttpException(
          'Server mengembalikan ${response.statusCode}: ${response.body}',
        );
      }
      if (!mounted) return;
      setState(() {
        _records = [
          record,
          ..._records.where((item) => item['id'] != id),
        ];
      });
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(
          const SnackBar(content: Text('Data berhasil dipulihkan.')),
        );
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context)
          ..hideCurrentSnackBar()
          ..showSnackBar(
            SnackBar(content: Text('Gagal memulihkan data: $error')),
          );
      }
    } finally {
      if (mounted) setState(() => _pendingRecordIds.remove(id));
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('Data Pelanggaran Helm'),
        actions: [
          IconButton(
            onPressed: _isLoading ? null : _loadRecords,
            tooltip: 'Muat ulang',
            icon: const Icon(Icons.refresh),
          ),
        ],
      ),
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 12, 12, 4),
            child: SegmentedButton<DeleteInteractionVariant>(
              segments: const [
                ButtonSegment(
                  value: DeleteInteractionVariant.confirmationDialog,
                  label: Text('A · Dialog'),
                ),
                ButtonSegment(
                  value: DeleteInteractionVariant.snackbarUndo,
                  label: Text('B · Undo'),
                ),
              ],
              selected: {_variant},
              showSelectedIcon: false,
              onSelectionChanged: (selection) {
                setState(() => _variant = selection.first);
              },
            ),
          ),
          Expanded(
            child: _isLoading
                ? const Center(child: CircularProgressIndicator())
                : _error != null
                    ? _ErrorState(message: _error!, onRetry: _loadRecords)
                    : _records.isEmpty
                        ? RefreshIndicator(
                            onRefresh: _loadRecords,
                            child: ListView(
                              physics: const AlwaysScrollableScrollPhysics(),
                              children: const [
                                SizedBox(height: 180),
                                Center(
                                  child: Text('Belum ada data pelanggaran.'),
                                ),
                              ],
                            ),
                          )
                        : RefreshIndicator(
                            onRefresh: _loadRecords,
                            child: ListView.separated(
                              physics: const AlwaysScrollableScrollPhysics(),
                              padding: const EdgeInsets.all(12),
                              itemCount: _records.length,
                              separatorBuilder: (_, __) =>
                                  const SizedBox(height: 8),
                              itemBuilder: (context, index) {
                                final record = _records[index];
                                final id = record['id']?.toString() ?? '';
                                return Card(
                                  child: ListTile(
                                    leading: const CircleAvatar(
                                      child: Icon(
                                        Icons.warning_amber_rounded,
                                      ),
                                    ),
                                    title: Text(
                                      '${record['tanggal'] ?? '-'}  '
                                      '${record['waktu'] ?? '-'}',
                                    ),
                                    subtitle: Text(
                                      '${record['lokasi'] ?? '-'}\n'
                                      'Confidence: '
                                      '${_formatConfidence(record['confidence'])}',
                                    ),
                                    isThreeLine: true,
                                    trailing: IconButton(
                                      tooltip: 'Hapus data',
                                      onPressed: _pendingRecordIds.contains(id)
                                          ? null
                                          : () => _deleteRecord(record),
                                      icon: const Icon(Icons.delete_outline),
                                    ),
                                    onTap: () => Navigator.of(context).push(
                                      MaterialPageRoute<void>(
                                        builder: (_) =>
                                            ViolationDetailPage(record: record),
                                      ),
                                    ),
                                  ),
                                );
                              },
                            ),
                          ),
          ),
        ],
      ),
    );
  }
}

class ViolationDetailPage extends StatelessWidget {
  const ViolationDetailPage({required this.record, super.key});

  final Map<String, dynamic> record;

  @override
  Widget build(BuildContext context) {
    final id = record['id']?.toString() ?? '';
    final imageUri = Uri.parse(
      '${apiBaseUrl.replaceFirst(RegExp(r'/+$'), '')}'
      '/api/helmet-violations/$id/evidence',
    );
    return Scaffold(
      appBar: AppBar(title: const Text('Detail Pelanggaran')),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          Text(
            '${record['tanggal'] ?? '-'}  ${record['waktu'] ?? '-'}',
            style: Theme.of(context).textTheme.titleLarge,
          ),
          const SizedBox(height: 8),
          Text('Lokasi: ${record['lokasi'] ?? '-'}'),
          Text('Jenis: ${record['jenis_pelanggaran'] ?? 'no_helmet'}'),
          Text('Confidence: ${_formatConfidence(record['confidence'])}'),
          const SizedBox(height: 16),
          ClipRRect(
            borderRadius: BorderRadius.circular(12),
            child: Image.network(
              imageUri.toString(),
              headers: {'X-API-Key': apiKey},
              fit: BoxFit.contain,
              loadingBuilder: (context, child, progress) {
                if (progress == null) return child;
                return const SizedBox(
                  height: 220,
                  child: Center(child: CircularProgressIndicator()),
                );
              },
              errorBuilder: (context, error, stackTrace) => const SizedBox(
                height: 220,
                child: Center(child: Text('Foto bukti tidak dapat dimuat.')),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _ErrorState extends StatelessWidget {
  const _ErrorState({required this.message, required this.onRetry});

  final String message;
  final Future<void> Function() onRetry;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(message, textAlign: TextAlign.center),
            const SizedBox(height: 12),
            FilledButton.icon(
              onPressed: onRetry,
              icon: const Icon(Icons.refresh),
              label: const Text('Coba lagi'),
            ),
          ],
        ),
      ),
    );
  }
}

String _formatConfidence(dynamic value) {
  if (value is! num) return '-';
  return '${(value * 100).toStringAsFixed(1)}%';
}

class HistoryHttpException implements Exception {
  const HistoryHttpException(this.message);

  final String message;

  @override
  String toString() => message;
}
