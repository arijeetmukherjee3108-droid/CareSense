import 'dart:io';
import 'package:flutter/material.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:frontend/services/history_service.dart';
import 'package:frontend/screens/result_screen.dart';
import 'package:frontend/screens/screening_screen.dart';
import 'package:frontend/screens/history_screen.dart';
import 'package:frontend/screens/profile_screen.dart';
import 'package:frontend/screens/meds_calendar_screen.dart';
import 'package:frontend/screens/ai_first_aid_screen.dart';
import 'package:url_launcher/url_launcher.dart';

class HomeScreen extends StatefulWidget {
  const HomeScreen({super.key});

  static void Function({
    String? prompt,
    String? category,
    Map<String, dynamic>? screeningContext,
    bool attachMeds,
  })? _activeChatOpener;

  /// Opens the AI Chat tab on the active [HomeScreen] with optional context.
  /// Returns true if handled by the mounted [HomeScreen], false otherwise.
  static bool openChatWithContext({
    String? prompt,
    String? category,
    Map<String, dynamic>? screeningContext,
    bool attachMeds = false,
  }) {
    final opener = _activeChatOpener;
    if (opener == null) return false;
    opener(
      prompt: prompt,
      category: category,
      screeningContext: screeningContext,
      attachMeds: attachMeds,
    );
    return true;
  }

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> {
  int _selectedIndex = 0;
  int _chatRequestToken = 0;
  int _chatRefreshToken = 0;
  String? _chatInitialPrompt;
  String? _chatInitialCategory;
  Map<String, dynamic>? _chatScreeningContext;
  bool _chatAttachMeds = false;

  @override
  void initState() {
    super.initState();
    HomeScreen._activeChatOpener = _openChatWithContext;
  }

  @override
  void dispose() {
    if (HomeScreen._activeChatOpener == _openChatWithContext) {
      HomeScreen._activeChatOpener = null;
    }
    super.dispose();
  }

  void _openChatWithContext({
    String? prompt,
    String? category,
    Map<String, dynamic>? screeningContext,
    bool attachMeds = false,
  }) {
    setState(() {
      _chatInitialPrompt = prompt;
      _chatInitialCategory = category;
      _chatScreeningContext = screeningContext != null
          ? Map<String, dynamic>.from(screeningContext)
          : null;
      _chatAttachMeds = attachMeds;
      _chatRequestToken++;
      _chatRefreshToken++;
      _selectedIndex = 2;
    });
  }

  @override
  Widget build(BuildContext context) {
    final List<Widget> pages = [
      _HomeDashboard(onProfileTap: () => setState(() => _selectedIndex = 3)),
      MedsCalendarScreen(
        onAskAI: ({prompt, category, attachMeds = false}) {
          _openChatWithContext(
            prompt: prompt,
            category: category,
            attachMeds: attachMeds,
          );
        },
      ),
      AIFirstAidScreen(
        initialPrompt: _chatInitialPrompt,
        initialCategory: _chatInitialCategory,
        screeningContext: _chatScreeningContext,
        attachMedsByDefault: _chatAttachMeds,
        requestToken: _chatRequestToken,
        refreshToken: _chatRefreshToken,
      ),
      const ProfileScreen(),
    ];
    return Scaffold(
      body: IndexedStack(
        index: _selectedIndex,
        children: pages,
      ),
      bottomNavigationBar: Container(
        decoration: BoxDecoration(
          boxShadow: [
            BoxShadow(
              color: Colors.black.withOpacity(0.05),
              blurRadius: 20,
              offset: const Offset(0, -5),
            ),
          ],
        ),
        child: BottomNavigationBar(
          currentIndex: _selectedIndex,
          onTap: (index) {
            setState(() {
              _selectedIndex = index;
              if (index == 2) {
                _chatRefreshToken++;
              }
            });
          },
          elevation: 0,
          backgroundColor: Theme.of(context).bottomNavigationBarTheme.backgroundColor ?? Theme.of(context).scaffoldBackgroundColor,
          selectedItemColor: Theme.of(context).primaryColor,
          unselectedItemColor: Colors.grey[400],
          selectedLabelStyle: const TextStyle(fontWeight: FontWeight.w600, fontSize: 12),
          unselectedLabelStyle: const TextStyle(fontWeight: FontWeight.w500, fontSize: 12),
          type: BottomNavigationBarType.fixed,
          items: const [
            BottomNavigationBarItem(
              icon: Padding(padding: EdgeInsets.only(bottom: 4), child: Icon(Icons.home_rounded)),
              label: 'Home',
            ),
            BottomNavigationBarItem(
              icon: Padding(padding: EdgeInsets.only(bottom: 4), child: Icon(Icons.medication_rounded)),
              label: 'Meds',
            ),
            BottomNavigationBarItem(
              icon: Padding(padding: EdgeInsets.only(bottom: 4), child: Icon(Icons.smart_toy_rounded)),
              label: 'AI Chat',
            ),
            BottomNavigationBarItem(
              icon: Padding(padding: EdgeInsets.only(bottom: 4), child: Icon(Icons.person_rounded)),
              label: 'Profile',
            ),
          ],
        ),
      ),
    );
  }
}

class _HomeDashboard extends StatefulWidget {
  final VoidCallback onProfileTap;
  
  const _HomeDashboard({required this.onProfileTap});

  @override
  State<_HomeDashboard> createState() => _HomeDashboardState();
}

class _HomeDashboardState extends State<_HomeDashboard> {
  Future<void> _openGoogleMaps() async {
    final Uri url = Uri.parse('https://www.google.com/maps/search/nearest+dermatologist');
    try {
      final launched = await launchUrl(url, mode: LaunchMode.externalApplication);
      if (!launched && mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Could not open Google Maps.')),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Could not open Google Maps.')),
        );
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    final user = FirebaseAuth.instance.currentUser;
    
    final String displayName = user?.displayName?.split(' ').first ?? 'Arijeet';
    
    final textColor = isDark ? const Color(0xFFF5F7F6) : Colors.black87;
    final subTextColor = isDark ? const Color(0xFFA9B5B3) : Colors.grey[600]!;
    final cardColor1 = isDark ? const Color(0xFF0D4F4B) : const Color(0xFFDBEAFE); 
    final cardColor2 = isDark ? const Color(0xFF1E2B3D) : Colors.grey[100]!;     
    final cardColor3 = isDark ? const Color(0xFF1E2B3D) : Colors.white;          

    return SafeArea(
      child: SingleChildScrollView(
        child: Padding(
          padding: const EdgeInsets.all(24.0),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'Welcome back',
                        style: TextStyle(color: subTextColor, fontSize: 14),
                      ),
                      const SizedBox(height: 4),
                      Text(
                        'Hello, $displayName!',
                        style: TextStyle(
                          color: textColor,
                          fontSize: 24,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                    ],
                  ),
                  GestureDetector(
                    onTap: widget.onProfileTap,
                    child: CircleAvatar(
                      radius: 24,
                      backgroundColor: theme.primaryColor.withOpacity(0.1),
                      backgroundImage: user?.photoURL != null ? NetworkImage(user!.photoURL!) : null,
                      child: user?.photoURL == null
                          ? Icon(Icons.person, color: theme.primaryColor)
                          : null,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 32),
              
              Container(
                width: double.infinity,
                padding: const EdgeInsets.all(24),
                decoration: BoxDecoration(
                  color: cardColor1,
                  borderRadius: BorderRadius.circular(24),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Preliminary Skin Screening',
                      style: TextStyle(
                        color: isDark ? Colors.white : const Color(0xFF1E3A8A),
                        fontSize: 20,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                    const SizedBox(height: 8),
                    Text(
                      'For informational and screening support only—not a medical diagnosis. Consult a qualified doctor.',
                      style: TextStyle(
                        color: isDark ? Colors.grey[200] : const Color(0xFF1E3A8A).withOpacity(0.8),
                        fontSize: 14,
                        height: 1.4,
                      ),
                    ),
                    const SizedBox(height: 24),
                    SizedBox(
                      width: double.infinity,
                      height: 56,
                      child: ElevatedButton(
                        onPressed: () async {
                          await Navigator.push(
                            context,
                            MaterialPageRoute(builder: (context) => const ScreeningScreen()),
                          );
                          setState(() {});
                        },
                        style: ElevatedButton.styleFrom(
                          backgroundColor: isDark ? const Color(0xFFF5F7F6) : const Color(0xFF2563EB),
                          elevation: 0,
                          padding: EdgeInsets.zero,
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(28),
                          ),
                        ),
                        child: Row(
                          mainAxisAlignment: MainAxisAlignment.center,
                          crossAxisAlignment: CrossAxisAlignment.center,
                          children: [
                            Icon(
                              Icons.document_scanner_outlined, 
                              color: isDark ? const Color(0xFF0D4F4B) : Colors.white,
                              size: 22,
                            ),
                            const SizedBox(width: 10),
                            Text(
                              'Start New Screening',
                              style: TextStyle(
                                fontSize: 16,
                                fontWeight: FontWeight.bold,
                                color: isDark ? const Color(0xFF0D4F4B) : Colors.white,
                                height: 1.2, 
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 32),
              
              Text(
                'Recent Screenings',
                style: TextStyle(
                  color: textColor,
                  fontSize: 18,
                  fontWeight: FontWeight.bold,
                ),
              ),
              const SizedBox(height: 16),
              FutureBuilder<List<Map<String, dynamic>>>(
                future: HistoryService.getHistory(),
                builder: (context, snapshot) {
                  if (snapshot.connectionState == ConnectionState.waiting) {
                    return const Center(child: CircularProgressIndicator());
                  }
                  final history = snapshot.data ?? [];
                  if (history.isEmpty) {
                    return Container(
                      width: double.infinity,
                      padding: const EdgeInsets.all(20),
                      decoration: BoxDecoration(
                        color: cardColor2,
                        borderRadius: BorderRadius.circular(16),
                      ),
                      child: Center(
                        child: Text(
                          'No recent screenings.\nStart a new screening above.',
                          textAlign: TextAlign.center,
                          style: TextStyle(color: subTextColor, fontSize: 14),
                        ),
                      ),
                    );
                  }
                  
                  final latest = history.first;
                  final isHighRisk = latest['riskTier'].toString().toLowerCase().contains('high');
                  final riskColor = isHighRisk ? Colors.redAccent : Colors.green;
                  final riskBg = isDark ? riskColor.withOpacity(0.2) : riskColor.withOpacity(0.1);
                  final riskText = isDark ? (isHighRisk ? Colors.red[300] : Colors.greenAccent) : riskColor;
                  
                  final loc = latest['localization'] ?? 'Unknown';
                  final title = loc.length > 1 ? '${loc[0].toUpperCase()}${loc.substring(1)} Lesion' : 'Lesion';
                  final imagePath = latest['imagePath'];
                  
                  final classNames = {
                    'nv': 'Melanocytic Nevus',
                    'mel': 'Melanoma',
                    'bkl': 'Benign Keratosis-like Lesion',
                    'bcc': 'Basal Cell Carcinoma',
                    'akiec': 'Actinic Keratoses',
                    'vasc': 'Vascular Lesion',
                    'df': 'Dermatofibroma',
                  };
                  final displayName = classNames[latest['prediction']] ?? latest['prediction'].toString().toUpperCase();
                  
                  return GestureDetector(
                    onTap: () {
                      if (latest['message'] != null) {
                         Navigator.push(
                           context,
                           MaterialPageRoute(
                             builder: (context) => ResultScreen(
                               prediction: latest['prediction'],
                               confidence: latest['confidence'],
                               riskTier: latest['riskTier'],
                               message: latest['message'],
                               heatmapBase64: latest['heatmapBase64'],
                             ),
                           ),
                         );
                      } else {
                         ScaffoldMessenger.of(context).showSnackBar(
                           const SnackBar(content: Text('Detailed analysis not available for this older record.')),
                         );
                      }
                    },
                    child: Container(
                      padding: const EdgeInsets.all(16),
                      decoration: BoxDecoration(
                        color: cardColor2,
                        borderRadius: BorderRadius.circular(16),
                      ),
                      child: Row(
                        children: [
                          ClipRRect(
                            borderRadius: BorderRadius.circular(12),
                            child: Container(
                              width: 60,
                              height: 60,
                              color: const Color(0xFFD4A373),
                              child: imagePath != null && File(imagePath).existsSync()
                                ? Image.file(File(imagePath), fit: BoxFit.cover)
                                : const Icon(Icons.lens_blur, color: Colors.brown, size: 30),
                            ),
                          ),
                          const SizedBox(width: 16),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  title,
                                  style: TextStyle(
                                    color: textColor,
                                    fontSize: 16,
                                    fontWeight: FontWeight.bold,
                                  ),
                                ),
                                const SizedBox(height: 8),
                                Row(
                                  children: [
                                    Flexible(
                                      child: Container(
                                        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                                        decoration: BoxDecoration(
                                          color: riskBg,
                                          borderRadius: BorderRadius.circular(8),
                                        ),
                                        child: Text(
                                          displayName,
                                          style: TextStyle(
                                            color: riskText,
                                            fontSize: 12,
                                            fontWeight: FontWeight.bold,
                                          ),
                                          overflow: TextOverflow.ellipsis,
                                        ),
                                      ),
                                    ),
                                    const SizedBox(width: 12),
                                    Text(
                                      latest['date'] != null ? latest['date'].toString().substring(0, 10) : 'Recent',
                                      style: TextStyle(
                                        color: subTextColor,
                                        fontSize: 13,
                                      ),
                                    ),
                                  ],
                                ),
                              ],
                            ),
                          ),
                          Icon(Icons.chevron_right, color: subTextColor),
                        ],
                      ),
                    ),
                  );
                },
              ),
              
              const SizedBox(height: 32),
              
              GestureDetector(
                onTap: _openGoogleMaps,
                child: Container(
                  width: double.infinity,
                  padding: const EdgeInsets.all(20),
                  decoration: BoxDecoration(
                    color: cardColor2, 
                    borderRadius: BorderRadius.circular(16),
                  ),
                  child: Row(
                    children: [
                      Container(
                        padding: const EdgeInsets.all(12),
                        decoration: BoxDecoration(
                          color: isDark ? const Color(0xFF126E68) : const Color(0xFFDBEAFE),
                          shape: BoxShape.circle,
                        ),
                        child: Icon(Icons.location_on_rounded, color: isDark ? const Color(0xFF27C7B8) : const Color(0xFF3B82F6)),
                      ),
                      const SizedBox(width: 16),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              'Find Nearby Clinics',
                              style: TextStyle(
                                color: textColor,
                                fontSize: 16,
                                fontWeight: FontWeight.bold,
                              ),
                            ),
                            const SizedBox(height: 4),
                            Text(
                              'Locate dermatologists near you',
                              style: TextStyle(
                                color: subTextColor,
                                fontSize: 13,
                              ),
                            ),
                          ],
                        ),
                      ),
                      Icon(Icons.arrow_forward_ios_rounded, color: subTextColor, size: 16),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 32),
              
              Text(
                'Health Tip of the Day',
                style: TextStyle(
                  color: textColor,
                  fontSize: 18,
                  fontWeight: FontWeight.bold,
                ),
              ),
              const SizedBox(height: 16),
              Container(
                padding: const EdgeInsets.all(20),
                decoration: BoxDecoration(
                  color: cardColor3,
                  borderRadius: BorderRadius.circular(16),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Icon(
                          Icons.auto_awesome, 
                          color: isDark ? const Color(0xFF27C7B8) : const Color(0xFF3B82F6),
                          size: 20,
                        ),
                        const SizedBox(width: 8),
                        Text(
                          'Understanding the ABCDEs',
                          style: TextStyle(
                            color: textColor,
                            fontSize: 16,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 12),
                    Text(
                      'Check spots for Asymmetry, Border irregularity, Color changes, Diameter > 6mm, and Evolving shape.',
                      style: TextStyle(
                        color: subTextColor,
                        fontSize: 14,
                        height: 1.5,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 24),
            ],
          ),
        ),
      ),
    );
  }
}
