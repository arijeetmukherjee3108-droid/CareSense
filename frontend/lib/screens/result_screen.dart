import 'dart:convert';
import 'package:flutter/material.dart';
import 'ai_first_aid_screen.dart';
import 'home_screen.dart';

class ResultScreen extends StatelessWidget {
  final String prediction;
  final double confidence;
  final String riskTier;
  final String message;
  final String? heatmapBase64;

  const ResultScreen({
    super.key,
    required this.prediction,
    required this.confidence,
    required this.riskTier,
    required this.message,
    this.heatmapBase64,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    
    // Hardcoding colors to exactly match the mockup design
    final bgColor = const Color(0xFF111111);
    final textColor = Colors.white;
    final subTextColor = Colors.grey[400]!;
    final cardColor = const Color(0xFF1E2633);

    Color riskColor;
    Color riskBgColor;
    IconData riskIcon;
    String displayTier;
    
    if (riskTier.toLowerCase().contains('high')) {
      if (confidence >= 0.75) {
        displayTier = "HIGH RISK";
        riskColor = const Color(0xFFEF4444); // Red
        riskBgColor = const Color(0xFF331111);
        riskIcon = Icons.warning_amber_rounded;
      } else {
        displayTier = "POSSIBLE HIGH RISK";
        riskColor = const Color(0xFFF97316); // Orange
        riskBgColor = const Color(0xFF431407);
        riskIcon = Icons.warning_amber_rounded;
      }
    } else {
      if (confidence >= 0.85) {
        displayTier = "BENIGN";
        riskColor = const Color(0xFF10B981); // Green
        riskBgColor = const Color(0xFF064E3B);
        riskIcon = Icons.check_circle_outline_rounded;
      } else if (confidence >= 0.50) {
        displayTier = "LOW/MODERATE";
        riskColor = const Color(0xFFFDBA74); // Light orange
        riskBgColor = const Color(0xFF432A15);
        riskIcon = Icons.info_outline_rounded;
      } else {
        displayTier = "UNCERTAIN";
        riskColor = const Color(0xFF94A3B8); // Slate gray
        riskBgColor = const Color(0xFF1E293B);
        riskIcon = Icons.help_outline_rounded;
      }
    }

    final classNames = {
      'nv': 'Melanocytic Nevus',
      'mel': 'Melanoma',
      'bkl': 'Benign Keratosis-like Lesion',
      'bcc': 'Basal Cell Carcinoma',
      'akiec': 'Actinic Keratoses',
      'vasc': 'Vascular Lesion',
      'df': 'Dermatofibroma',
    };
    
    final displayName = classNames[prediction] ?? prediction.toUpperCase();
    final recommendation = riskTier.toLowerCase().contains('high')
        ? 'Immediate dermatologist consultation is strongly advised.'
        : 'Routine monitoring recommended. Consult a doctor if you notice any changes.';

    return Scaffold(
      backgroundColor: bgColor,
      appBar: AppBar(
        title: const Text('Analysis Result', style: TextStyle(fontWeight: FontWeight.bold)),
        backgroundColor: Colors.transparent,
        elevation: 0,
        foregroundColor: textColor,
        centerTitle: false,
      ),
      body: SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(24.0),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              Container(
                width: double.infinity,
                margin: const EdgeInsets.only(bottom: 16),
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: const Color(0xFF2D2210),
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(color: Colors.amber[700]!.withValues(alpha: 0.6)),
                ),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Icon(Icons.science_outlined, size: 18, color: Colors.amber[400]),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        'Experimental — Trained on HAM10000 dermoscopic images, not validated for standard phone photos. For educational use only.',
                        style: TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w600,
                          color: Colors.amber[200],
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 10),
              
              Container(
                padding: const EdgeInsets.all(24),
                decoration: BoxDecoration(
                  color: riskBgColor,
                  shape: BoxShape.circle,
                ),
                child: Icon(riskIcon, size: 56, color: riskColor),
              ),
              const SizedBox(height: 24),
              Text(
                displayTier,
                style: TextStyle(
                  fontSize: 22,
                  fontWeight: FontWeight.w900,
                  color: riskColor,
                  letterSpacing: 1.2,
                ),
              ),
              const SizedBox(height: 12),
              Text(
                'AI Confidence: ${(confidence * 100).toStringAsFixed(1)}%',
                style: TextStyle(
                  fontSize: 15,
                  fontWeight: FontWeight.w500,
                  color: subTextColor,
                ),
              ),
              const SizedBox(height: 40),
              
              Container(
                padding: const EdgeInsets.all(24),
                width: double.infinity,
                decoration: BoxDecoration(
                  color: cardColor,
                  borderRadius: BorderRadius.circular(24),
                  boxShadow: [
                    if (!isDark)
                      BoxShadow(
                        color: Colors.black.withOpacity(0.05),
                        blurRadius: 20,
                        offset: const Offset(0, 10),
                      )
                  ],
                ),
                child: Column(
                  children: [
                    Text(
                      'MOST LIKELY MATCH',
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w800,
                        color: const Color(0xFF9EACB9),
                        letterSpacing: 1.5,
                      ),
                    ),
                    const SizedBox(height: 16),
                    Text(
                      displayName,
                      style: TextStyle(
                        fontSize: 24,
                        fontWeight: FontWeight.w900,
                        color: textColor,
                      ),
                      textAlign: TextAlign.center,
                    ),
                    const SizedBox(height: 24),
                    Divider(color: Colors.white.withOpacity(0.1)),
                    const SizedBox(height: 24),
                    Text(
                      message,
                      style: TextStyle(
                        fontSize: 15,
                        height: 1.5,
                        color: textColor,
                      ),
                      textAlign: TextAlign.center,
                    ),
                    const SizedBox(height: 24),
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 16),
                      decoration: BoxDecoration(
                        color: riskBgColor,
                        borderRadius: BorderRadius.circular(12),
                      ),
                      child: Row(
                        children: [
                          Icon(Icons.medical_information_outlined, color: riskColor, size: 24),
                          const SizedBox(width: 16),
                          Expanded(
                            child: Text(
                              recommendation,
                              style: TextStyle(
                                fontSize: 13,
                                fontWeight: FontWeight.w500,
                                color: riskColor,
                                height: 1.4,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
              
              if (heatmapBase64 != null) ...[
                const SizedBox(height: 40),
                Align(
                  alignment: Alignment.centerLeft,
                  child: Text(
                    'AI Attention Map (Grad-CAM)',
                    style: TextStyle(
                      fontSize: 16,
                      fontWeight: FontWeight.bold,
                      color: textColor,
                    ),
                  ),
                ),
                const SizedBox(height: 16),
                ClipRRect(
                  borderRadius: BorderRadius.circular(20),
                  child: Image.memory(
                    base64Decode(heatmapBase64!),
                    width: double.infinity,
                    height: 250,
                    fit: BoxFit.cover,
                  ),
                ),
                const SizedBox(height: 12),
                Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Icon(Icons.info_outline, size: 16, color: subTextColor),
                    const SizedBox(width: 8),
                    Text(
                      'Red areas indicate AI focus zones.',
                      style: TextStyle(fontSize: 13, color: subTextColor),
                    ),
                  ],
                ),
              ],
              
              const SizedBox(height: 36),
              SizedBox(
                width: double.infinity,
                height: 54,
                child: ElevatedButton.icon(
                  onPressed: () {
                    final Map<String, dynamic> screeningContext = {
                      'predicted_class': prediction,
                      'confidence': confidence,
                      'risk_level': riskTier,
                    };
                    final String prompt =
                        'Explain what $displayName (${prediction.toUpperCase()}) means, '
                        'how to interpret this screening result, and what questions I should ask a dermatologist.';

                    final handled = HomeScreen.openChatWithContext(
                      prompt: prompt,
                      category: 'dermatology',
                      screeningContext: screeningContext,
                      attachMeds: false,
                    );
                    if (handled) {
                      Navigator.of(context).popUntil((route) => route.isFirst);
                    } else {
                      Navigator.push(
                        context,
                        MaterialPageRoute(
                          builder: (context) => AIFirstAidScreen(
                            initialPrompt: prompt,
                            initialCategory: 'dermatology',
                            screeningContext: screeningContext,
                          ),
                        ),
                      );
                    }
                  },
                  icon: const Icon(Icons.smart_toy_rounded, size: 20),
                  label: const Text(
                    'Ask AI about this result',
                    style: TextStyle(fontSize: 15, fontWeight: FontWeight.bold),
                  ),
                  style: ElevatedButton.styleFrom(
                    backgroundColor: const Color(0xFF126E68),
                    foregroundColor: Colors.white,
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(16),
                    ),
                    elevation: 0,
                  ),
                ),
              ),
              const SizedBox(height: 12),
              SizedBox(
                width: double.infinity,
                height: 56,
                child: ElevatedButton(
                  onPressed: () {
                    Navigator.of(context).popUntil((route) => route.isFirst);
                  },
                  style: ElevatedButton.styleFrom(
                    backgroundColor: const Color(0xFF6366F1), // Bright purple from mockup
                    foregroundColor: Colors.white,
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
                    elevation: 0,
                  ),
                  child: const Text('Back to Dashboard', style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold)),
                ),
              ),
              const SizedBox(height: 20),
            ],
          ),
        ),
      ),
    );
  }
}
