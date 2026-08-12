import 'package:flutter/material.dart';
import '../services/history_service.dart';

class HistoryScreen extends StatefulWidget {
  const HistoryScreen({super.key});

  @override
  State<HistoryScreen> createState() => _HistoryScreenState();
}

class _HistoryScreenState extends State<HistoryScreen> {
  List<Map<String, dynamic>> _history = [];
  bool _isLoading = true;

  @override
  void initState() {
    super.initState();
    _loadHistory();
  }

  Future<void> _loadHistory() async {
    final history = await HistoryService.getHistory();
    setState(() {
      _history = history;
      _isLoading = false;
    });
  }
  
  String _formatDate(String isoString) {
    final date = DateTime.parse(isoString);
    return "${date.day}/${date.month}/${date.year} at ${date.hour}:${date.minute.toString().padLeft(2, '0')}";
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    
    final classNames = {
      'nv': 'Melanocytic Nevus',
      'mel': 'Melanoma',
      'bkl': 'Benign Keratosis-like Lesion',
      'bcc': 'Basal Cell Carcinoma',
      'akiec': 'Actinic Keratoses',
      'vasc': 'Vascular Lesion',
      'df': 'Dermatofibroma',
    };

    return Scaffold(
      appBar: AppBar(
        title: const Text('Screening History', style: TextStyle(fontWeight: FontWeight.bold)),
        backgroundColor: Colors.transparent,
        elevation: 0,
        actions: [
          if (_history.isNotEmpty)
            IconButton(
              icon: const Icon(Icons.delete_outline, color: Colors.redAccent),
              onPressed: () async {
                await HistoryService.clearHistory();
                _loadHistory();
              },
            )
        ],
      ),
      body: _isLoading
          ? const Center(child: CircularProgressIndicator())
          : _history.isEmpty
              ? const Center(
                  child: Text(
                    'No past screenings found.\nRun your first analysis!',
                    textAlign: TextAlign.center,
                    style: TextStyle(fontSize: 16, color: Colors.grey),
                  ),
                )
              : ListView.builder(
                  padding: const EdgeInsets.all(16),
                  itemCount: _history.length,
                  itemBuilder: (context, index) {
                    final item = _history[index];
                    final isHighRisk = item['riskTier'].toString().toLowerCase().contains('high');
                    final riskColor = isHighRisk ? Colors.redAccent : Colors.green;
                    final displayName = classNames[item['prediction']] ?? item['prediction'].toString().toUpperCase();
                    
                    return Card(
                      margin: const EdgeInsets.only(bottom: 16),
                      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
                      elevation: 2,
                      child: ListTile(
                        contentPadding: const EdgeInsets.symmetric(horizontal: 20, vertical: 12),
                        leading: CircleAvatar(
                          backgroundColor: riskColor.withOpacity(0.1),
                          child: Icon(
                            isHighRisk ? Icons.warning_amber_rounded : Icons.check_circle_outline,
                            color: riskColor,
                          ),
                        ),
                        title: Text(
                          displayName,
                          style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 16),
                        ),
                        subtitle: Padding(
                          padding: const EdgeInsets.only(top: 8.0),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text('Risk: ${item['riskTier']}'),
                              Text('Confidence: ${(item['confidence'] * 100).toStringAsFixed(1)}%'),
                              const SizedBox(height: 4),
                              Text(
                                _formatDate(item['date']),
                                style: const TextStyle(fontSize: 12, color: Colors.grey),
                              ),
                            ],
                          ),
                        ),
                        trailing: IconButton(
                          icon: const Icon(Icons.delete_outline, color: Colors.redAccent),
                          onPressed: () async {
                            await HistoryService.deleteItem(index);
                            _loadHistory();
                          },
                        ),
                      ),
                    );
                  },
                ),
    );
  }
}
