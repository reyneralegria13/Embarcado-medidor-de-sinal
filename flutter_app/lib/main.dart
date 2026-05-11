import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_blue_plus/flutter_blue_plus.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:path_provider/path_provider.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:share_plus/share_plus.dart';

final Guid kServiceUuid = Guid('8f2a1c10-8a9c-4b5d-a1b5-9b2a2bbf6f70');
final Guid kMetricsUuid = Guid('8f2a1c11-8a9c-4b5d-a1b5-9b2a2bbf6f70');
final Guid kControlUuid = Guid('8f2a1c12-8a9c-4b5d-a1b5-9b2a2bbf6f70');
final Guid kScanUuid = Guid('8f2a1c13-8a9c-4b5d-a1b5-9b2a2bbf6f70');
final Guid kStatusUuid = Guid('8f2a1c14-8a9c-4b5d-a1b5-9b2a2bbf6f70');

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(const MetricsApp());
}

class MetricsApp extends StatelessWidget {
  const MetricsApp({super.key});

  @override
  Widget build(BuildContext context) {
    final colorScheme = const ColorScheme.light(
      primary: Color(0xFF006E6D),
      secondary: Color(0xFFF6A03B),
      surface: Color(0xFFF6F3EE),
      background: Color(0xFFFAF9F7),
      onPrimary: Colors.white,
      onSecondary: Color(0xFF2B1F0F),
      onSurface: Color(0xFF1F1B16),
    );

    return MaterialApp(
      title: 'Medidor WiFi',
      theme: ThemeData(
        useMaterial3: true,
        colorScheme: colorScheme,
        textTheme: GoogleFonts.spaceGroteskTextTheme(),
        cardTheme: CardThemeData(
          color: colorScheme.surface,
          elevation: 2,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(16),
          ),
        ),
      ),
      home: const HomePage(),
    );
  }
}

class HomePage extends StatefulWidget {
  const HomePage({super.key});

  @override
  State<HomePage> createState() => _HomePageState();
}

class _HomePageState extends State<HomePage> {
  final TextEditingController _ssidController = TextEditingController();
  final TextEditingController _passController = TextEditingController();
  final TextEditingController _pingController = TextEditingController(
    text: '8.8.8.8',
  );

  StreamSubscription<List<ScanResult>>? _scanResultsSub;
  StreamSubscription<bool>? _isScanningSub;
  StreamSubscription<List<int>>? _metricsSub;
  StreamSubscription<List<int>>? _scanSub;
  StreamSubscription<List<int>>? _statusSub;

  List<ScanResult> _scanResults = [];
  BluetoothDevice? _device;
  BluetoothCharacteristic? _metricsChar;
  BluetoothCharacteristic? _controlChar;
  BluetoothCharacteristic? _scanChar;
  BluetoothCharacteristic? _statusChar;

  MetricSample? _lastSample;
  final List<MetricSample> _samples = [];
  final Map<String, WifiNetwork> _networks = {};

  bool _isScanning = false;
  bool _isConnecting = false;
  bool _isConnected = false;
  bool _recording = false;
  String _statusText = 'Desconectado';
  String _metricsBuffer = '';
  String _scanBuffer = '';
  String _statusBuffer = '';

  @override
  void initState() {
    super.initState();
    _isScanningSub = FlutterBluePlus.isScanning.listen((value) {
      if (mounted) {
        setState(() {
          _isScanning = value;
        });
      }
    });

    _scanResultsSub = FlutterBluePlus.scanResults.listen((results) {
      if (mounted) {
        setState(() {
          _scanResults = results;
        });
      }
    });
  }

  @override
  void dispose() {
    _isScanningSub?.cancel();
    _scanResultsSub?.cancel();
    _metricsSub?.cancel();
    _scanSub?.cancel();
    _statusSub?.cancel();
    _ssidController.dispose();
    _passController.dispose();
    _pingController.dispose();
    super.dispose();
  }

  Future<void> _ensurePermissions() async {
    if (!Platform.isAndroid) {
      return;
    }

    await Permission.bluetoothScan.request();
    await Permission.bluetoothConnect.request();
    await Permission.locationWhenInUse.request();
  }

  Future<void> _startScan() async {
    await _ensurePermissions();
    setState(() {
      _scanResults = [];
    });
    await FlutterBluePlus.startScan(
      timeout: const Duration(seconds: 6),
      withServices: [kServiceUuid],
    );
  }

  Future<void> _connect(BluetoothDevice device) async {
    setState(() {
      _isConnecting = true;
      _statusText = 'Conectando...';
    });

    try {
      await device.connect(timeout: const Duration(seconds: 10));
    } catch (_) {
      await device.disconnect();
      await device.connect(timeout: const Duration(seconds: 10));
    }

    final services = await device.discoverServices();
    BluetoothService? service;
    for (final item in services) {
      if (item.uuid == kServiceUuid) {
        service = item;
        break;
      }
    }

    if (service == null) {
      setState(() {
        _statusText = 'Servico BLE nao encontrado';
        _isConnecting = false;
      });
      return;
    }

    _metricsChar = _findChar(service, kMetricsUuid);
    _controlChar = _findChar(service, kControlUuid);
    _scanChar = _findChar(service, kScanUuid);
    _statusChar = _findChar(service, kStatusUuid);

    await _metricsChar?.setNotifyValue(true);
    await _scanChar?.setNotifyValue(true);
    await _statusChar?.setNotifyValue(true);

    _metricsSub?.cancel();
    _metricsSub = _metricsChar?.onValueReceived.listen(_handleMetricsValue);

    _scanSub?.cancel();
    _scanSub = _scanChar?.onValueReceived.listen(_handleScanValue);

    _statusSub?.cancel();
    _statusSub = _statusChar?.onValueReceived.listen(_handleStatusValue);

    setState(() {
      _device = device;
      _isConnected = true;
      _isConnecting = false;
      _statusText = 'Conectado';
    });
  }

  BluetoothCharacteristic? _findChar(BluetoothService service, Guid uuid) {
    for (final characteristic in service.characteristics) {
      if (characteristic.uuid == uuid) {
        return characteristic;
      }
    }
    return null;
  }

  Future<void> _disconnect() async {
    await _device?.disconnect();
    setState(() {
      _device = null;
      _isConnected = false;
      _statusText = 'Desconectado';
    });
  }

  String _decodeBle(List<int> value) {
    if (value.isEmpty) {
      return '';
    }
    final decoded = latin1.decode(value);
    return decoded.replaceAll('\u0000', '');
  }

  List<String> _consumeLines(
    String buffer,
    void Function(String) updateBuffer,
  ) {
    final parts = buffer.split('\n');
    if (parts.length == 1) {
      updateBuffer(buffer);
      return const [];
    }
    final tail = parts.removeLast();
    updateBuffer(tail);
    return parts;
  }

  void _handleMetricsValue(List<int> value) {
    _metricsBuffer += _decodeBle(value);
    final lines = _consumeLines(
      _metricsBuffer,
      (tail) => _metricsBuffer = tail,
    );
    for (final raw in lines) {
      final line = raw.trim();
      if (line.isEmpty) {
        continue;
      }
      final sample = MetricSample.fromCsv(line);
      if (sample == null) {
        continue;
      }
      setState(() {
        _lastSample = sample;
        if (_recording) {
          _samples.add(sample);
        }
      });
    }
  }

  void _handleScanValue(List<int> value) {
    _scanBuffer += _decodeBle(value);
    final lines = _consumeLines(_scanBuffer, (tail) => _scanBuffer = tail);
    for (final raw in lines) {
      final line = raw.trim();
      if (line.isEmpty) {
        continue;
      }
      if (line.startsWith('SCAN|')) {
        final parts = line.split('|');
        if (parts.length >= 5) {
          final ssid = parts[1];
          final rssi = int.tryParse(parts[2]) ?? 0;
          final channel = int.tryParse(parts[3]) ?? 0;
          final security = parts[4];
          setState(() {
            _networks[ssid] = WifiNetwork(
              ssid: ssid,
              rssi: rssi,
              channel: channel,
              security: security,
            );
          });
        }
      } else if (line.startsWith('SCAN_DONE|')) {
        setState(() {
          _statusText = 'Scan WiFi finalizado';
        });
      }
    }
  }

  void _handleStatusValue(List<int> value) {
    _statusBuffer += _decodeBle(value);
    final lines = _consumeLines(_statusBuffer, (tail) => _statusBuffer = tail);
    for (final raw in lines) {
      final line = raw.trim();
      if (line.isEmpty) {
        continue;
      }
      setState(() {
        _statusText = line;
      });
    }
  }

  Future<void> _sendWifiScan() async {
    _networks.clear();
    await _controlChar?.write(utf8.encode('SCAN'), withoutResponse: false);
    setState(() {
      _statusText = 'Solicitando scan WiFi';
    });
  }

  Future<void> _sendWifiConfig() async {
    final ssid = _ssidController.text.trim();
    final pass = _passController.text.trim();
    if (ssid.isEmpty) {
      return;
    }
    final cmd = 'WIFI|$ssid|$pass';
    await _controlChar?.write(utf8.encode(cmd), withoutResponse: false);
    setState(() {
      _statusText = 'Enviando WiFi';
    });
  }

  Future<void> _sendPingHost() async {
    final host = _pingController.text.trim();
    if (host.isEmpty) {
      return;
    }
    final cmd = 'PING|$host';
    await _controlChar?.write(utf8.encode(cmd), withoutResponse: false);
    setState(() {
      _statusText = 'Atualizando ping';
    });
  }

  Future<void> _saveCsv() async {
    if (_samples.isEmpty) {
      return;
    }

    final buffer = StringBuffer();
    buffer.writeln(MetricSample.csvHeader);
    for (final sample in _samples) {
      buffer.writeln(sample.toCsv());
    }

    final dir = await getApplicationDocumentsDirectory();
    final timestamp = DateTime.now().toIso8601String().replaceAll(':', '-');
    final file = File('${dir.path}/wifi_metrics_$timestamp.csv');
    await file.writeAsString(buffer.toString());

    await Share.shareXFiles([XFile(file.path)]);
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('Medidor WiFi BLE'),
        backgroundColor: Theme.of(context).colorScheme.surface,
      ),
      body: Container(
        decoration: const BoxDecoration(
          gradient: LinearGradient(
            colors: [Color(0xFFF9F4EC), Color(0xFFEAF2F1)],
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
          ),
        ),
        child: SafeArea(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                _buildStatusCard(context),
                const SizedBox(height: 16),
                _buildBluetoothSection(context),
                const SizedBox(height: 16),
                _buildWifiSection(context),
                const SizedBox(height: 16),
                _buildMetricsSection(context),
                const SizedBox(height: 16),
                _buildCsvSection(context),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildStatusCard(BuildContext context) {
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Row(
          children: [
            Icon(
              _isConnected
                  ? Icons.bluetooth_connected
                  : Icons.bluetooth_disabled,
              color: _isConnected ? Colors.teal : Colors.grey,
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Text(
                _statusText,
                style: Theme.of(context).textTheme.titleMedium,
              ),
            ),
            if (_isConnected)
              TextButton(
                onPressed: _disconnect,
                child: const Text('Desconectar'),
              ),
          ],
        ),
      ),
    );
  }

  Widget _buildBluetoothSection(BuildContext context) {
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('Bluetooth', style: Theme.of(context).textTheme.titleLarge),
            const SizedBox(height: 12),
            Wrap(
              spacing: 12,
              children: [
                ElevatedButton.icon(
                  onPressed: _isScanning ? null : _startScan,
                  icon: const Icon(Icons.search),
                  label: Text(_isScanning ? 'Escaneando' : 'Escanear'),
                ),
                if (_isConnecting) const Text('Conectando...'),
              ],
            ),
            const SizedBox(height: 12),
            if (_scanResults.isEmpty)
              const Text('Nenhum dispositivo encontrado')
            else
              Column(
                children: _scanResults
                    .map(
                      (result) => ListTile(
                        title: Text(_deviceName(result.device)),
                        subtitle: Text('RSSI: ${result.rssi}'),
                        trailing: ElevatedButton(
                          onPressed: _isConnected
                              ? null
                              : () => _connect(result.device),
                          child: const Text('Conectar'),
                        ),
                      ),
                    )
                    .toList(),
              ),
          ],
        ),
      ),
    );
  }

  Widget _buildWifiSection(BuildContext context) {
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('WiFi', style: Theme.of(context).textTheme.titleLarge),
            const SizedBox(height: 12),
            Wrap(
              spacing: 12,
              children: [
                ElevatedButton.icon(
                  onPressed: _isConnected ? _sendWifiScan : null,
                  icon: const Icon(Icons.wifi_find),
                  label: const Text('Buscar redes'),
                ),
              ],
            ),
            const SizedBox(height: 12),
            if (_networks.isNotEmpty)
              Column(
                children: _networks.values
                    .map(
                      (network) => ListTile(
                        title: Text(network.ssid),
                        subtitle: Text(
                          'RSSI: ${network.rssi}  CH: ${network.channel}  ${network.security}',
                        ),
                        onTap: () {
                          _ssidController.text = network.ssid;
                        },
                      ),
                    )
                    .toList(),
              )
            else
              const Text('Nenhuma rede carregada'),
            const SizedBox(height: 12),
            TextField(
              controller: _ssidController,
              decoration: const InputDecoration(
                labelText: 'SSID',
                border: OutlineInputBorder(),
              ),
            ),
            const SizedBox(height: 8),
            TextField(
              controller: _passController,
              obscureText: true,
              decoration: const InputDecoration(
                labelText: 'Senha',
                border: OutlineInputBorder(),
              ),
            ),
            const SizedBox(height: 8),
            Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: _pingController,
                    decoration: const InputDecoration(
                      labelText: 'Ping host',
                      border: OutlineInputBorder(),
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                ElevatedButton(
                  onPressed: _isConnected ? _sendPingHost : null,
                  child: const Text('Atualizar'),
                ),
              ],
            ),
            const SizedBox(height: 12),
            ElevatedButton.icon(
              onPressed: _isConnected ? _sendWifiConfig : null,
              icon: const Icon(Icons.wifi),
              label: const Text('Enviar WiFi'),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildMetricsSection(BuildContext context) {
    final sample = _lastSample;
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('Metricas', style: Theme.of(context).textTheme.titleLarge),
            const SizedBox(height: 12),
            if (sample == null)
              const Text('Sem dados ainda')
            else
              Wrap(
                spacing: 12,
                runSpacing: 12,
                children: [
                  _metricChip('SSID', sample.ssid),
                  _metricChip('RSSI', '${sample.rssi} dBm'),
                  _metricChip('Qualidade', '${sample.quality}%'),
                  _metricChip(
                    'Latencia',
                    sample.latencyMs >= 0 ? '${sample.latencyMs} ms' : '--',
                  ),
                  _metricChip(
                    'Jitter',
                    sample.jitterMs >= 0 ? '${sample.jitterMs} ms' : '--',
                  ),
                  _metricChip('Perda', '${sample.lossPct}%'),
                ],
              ),
          ],
        ),
      ),
    );
  }

  Widget _buildCsvSection(BuildContext context) {
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('Coleta CSV', style: Theme.of(context).textTheme.titleLarge),
            const SizedBox(height: 12),
            Row(
              children: [
                Switch(
                  value: _recording,
                  onChanged: (value) {
                    setState(() {
                      _recording = value;
                    });
                  },
                ),
                const SizedBox(width: 8),
                Text(_recording ? 'Gravando' : 'Parado'),
                const Spacer(),
                Text('Amostras: ${_samples.length}'),
              ],
            ),
            const SizedBox(height: 12),
            Wrap(
              spacing: 12,
              children: [
                ElevatedButton.icon(
                  onPressed: _samples.isEmpty ? null : _saveCsv,
                  icon: const Icon(Icons.download),
                  label: const Text('Salvar CSV'),
                ),
                TextButton(
                  onPressed: _samples.isEmpty
                      ? null
                      : () {
                          setState(() {
                            _samples.clear();
                          });
                        },
                  child: const Text('Limpar'),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _metricChip(String label, String value) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      decoration: BoxDecoration(
        color: const Color(0xFFEEF4F3),
        borderRadius: BorderRadius.circular(12),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            label,
            style: const TextStyle(fontSize: 12, color: Color(0xFF5D6C6B)),
          ),
          const SizedBox(height: 4),
          Text(value, style: const TextStyle(fontWeight: FontWeight.w600)),
        ],
      ),
    );
  }

  String _deviceName(BluetoothDevice device) {
    if (device.platformName.isNotEmpty) {
      return device.platformName;
    }
    return 'Dispositivo ${device.remoteId}';
  }
}

class MetricSample {
  MetricSample({
    required this.deviceMs,
    required this.rssi,
    required this.quality,
    required this.latencyMs,
    required this.jitterMs,
    required this.lossPct,
    required this.ssid,
    required this.receivedAt,
  });

  final int deviceMs;
  final int rssi;
  final int quality;
  final int latencyMs;
  final int jitterMs;
  final int lossPct;
  final String ssid;
  final DateTime receivedAt;

  static const String csvHeader =
      'received_at,device_ms,rssi,quality,latency_ms,jitter_ms,loss_pct,ssid';

  static MetricSample? fromCsv(String line) {
    final parts = line.split(',');
    if (parts.length < 7) {
      return null;
    }

    final deviceMs = int.tryParse(parts[0]) ?? 0;
    final rssi = int.tryParse(parts[1]) ?? 0;
    final quality = int.tryParse(parts[2]) ?? 0;
    final latency = int.tryParse(parts[3]) ?? -1;
    final jitter = int.tryParse(parts[4]) ?? -1;
    final loss = int.tryParse(parts[5]) ?? 0;
    final ssid = parts.sublist(6).join(',');

    return MetricSample(
      deviceMs: deviceMs,
      rssi: rssi,
      quality: quality,
      latencyMs: latency,
      jitterMs: jitter,
      lossPct: loss,
      ssid: ssid,
      receivedAt: DateTime.now(),
    );
  }

  String toCsv() {
    return '${receivedAt.toIso8601String()},$deviceMs,$rssi,$quality,$latencyMs,$jitterMs,$lossPct,$ssid';
  }
}

class WifiNetwork {
  WifiNetwork({
    required this.ssid,
    required this.rssi,
    required this.channel,
    required this.security,
  });

  final String ssid;
  final int rssi;
  final int channel;
  final String security;
}
