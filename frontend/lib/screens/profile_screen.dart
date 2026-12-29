import 'package:flutter/material.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:google_sign_in/google_sign_in.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:frontend/services/history_service.dart';
import 'package:frontend/services/sync_service.dart';
import 'package:frontend/screens/history_screen.dart';
import 'package:frontend/screens/prescription_history_screen.dart';
import 'package:frontend/screens/profile_edit_screen.dart';
import 'package:frontend/core/api_constants.dart';
import 'package:frontend/core/app_routes.dart';
import 'package:frontend/main.dart';
import 'login_screen.dart';

class ProfileScreen extends StatefulWidget {
  const ProfileScreen({super.key});

  @override
  State<ProfileScreen> createState() => _ProfileScreenState();
}

class _ProfileScreenState extends State<ProfileScreen> {
  int _totalScreenings = 0;
  bool _isDarkMode = false;
  String _phoneNumber = '8269006900';
  bool _isDeletingData = false;

  @override
  void initState() {
    super.initState();
    _loadProfileData();
  }

  Future<void> _loadProfileData() async {
    final history = await HistoryService.getHistory();
    final prefs = await SharedPreferences.getInstance();
    if (mounted) {
      setState(() {
        _totalScreenings = history.length;
        _phoneNumber = prefs.getString('user_phone') ?? '8269006900';
        _isDarkMode = themeNotifier.value == ThemeMode.dark;
      });
    }
  }

  Future<void> _confirmAndDeleteAllData() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Delete My Data?'),
        content: const Text(
          'This will permanently delete all your saved medications, adherence logs, '
          'and scheduled reminders from both this device and the cloud. '
          'This action cannot be undone.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Cancel'),
          ),
          ElevatedButton(
            onPressed: () => Navigator.pop(context, true),
            style: ElevatedButton.styleFrom(
              backgroundColor: Color(0xFFB84A4A),
              foregroundColor: Colors.white,
            ),
            child: const Text('Delete Permanently'),
          ),
        ],
      ),
    );
    if (confirmed != true) return;

    setState(() => _isDeletingData = true);
    try {
      await SyncService.deleteAllUserData();
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('All medications, adherence logs, and reminders have been deleted.'),
        ),
      );
      _loadProfileData();
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Could not delete data: $e')),
      );
    } finally {
      if (mounted) setState(() => _isDeletingData = false);
    }
  }

  Future<void> _logout(BuildContext context) async {
    await GoogleSignIn().signOut();
    await FirebaseAuth.instance.signOut();
    
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool('is_logged_in', false);
    await prefs.setBool('is_onboarded', false);
    await prefs.remove('user_phone');
    await prefs.remove('user_prior_disease');
    await prefs.remove('user_medical_reports');

    if (!context.mounted) return;
    Navigator.pushAndRemoveUntil(
      context,
      MaterialPageRoute(builder: (context) => const LoginScreen()),
      (route) => false,
    );
  }

  void _showDeveloperDialog() {
    final TextEditingController controller = TextEditingController(text: ApiConstants.baseUrl);
    showDialog(
      context: context,
      builder: (context) {
        return AlertDialog(
          title: const Text('Developer Settings'),
          content: TextField(
            controller: controller,
            decoration: const InputDecoration(
              labelText: 'API Base URL (Pinggy/Ngrok)',
              hintText: 'https://...',
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('Cancel'),
            ),
            ElevatedButton(
              onPressed: () async {
                await ApiConstants.updateBaseUrl(controller.text.trim());
                SyncService.syncAll();
                if (context.mounted) {
                  Navigator.pop(context);
                  ScaffoldMessenger.of(context).showSnackBar(
                    const SnackBar(content: Text('API URL updated successfully!')),
                  );
                }
              },
              child: const Text('Save'),
            ),
          ],
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final user = FirebaseAuth.instance.currentUser;
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;

    final cardColor = isDark ? const Color(0xFF1E261F) : const Color(0xFFFAFBF7);
    final textColor = isDark ? const Color(0xFFF3F5EE) : const Color(0xFF1F2B21);
    final subTextColor = isDark ? const Color(0xFFAAB5A8) : const Color(0xFF58695A);
    final borderColor = isDark ? Colors.white12 : const Color(0xFFD4DAC2);

    return Scaffold(
      backgroundColor: theme.scaffoldBackgroundColor,
      appBar: AppBar(
        title: const Text('My Profile', style: TextStyle(fontWeight: FontWeight.bold)),
        backgroundColor: Colors.transparent,
        elevation: 0,
        actions: [
          IconButton(
            icon: const Icon(Icons.edit_outlined),
            onPressed: () async {
              final updated = await Navigator.push<bool>(
                context,
                CareSensePageRoute(
                  builder: (context) => ProfileEditScreen(
                    isEditMode: true,
                    onSaved: _loadProfileData,
                  ),
                ),
              );
              if (updated == true) {
                _loadProfileData();
              }
            },
            tooltip: 'Edit Profile',
          ),
        ],
      ),
      body: SingleChildScrollView(
        padding: const EdgeInsets.symmetric(horizontal: 24.0, vertical: 16.0),
        child: Column(
          children: [
            // Profile Header
            GestureDetector(
              onLongPress: _showDeveloperDialog,
              child: CircleAvatar(
                radius: 50,
                backgroundColor: theme.primaryColor.withValues(alpha: 0.1),
                backgroundImage: user?.photoURL != null ? NetworkImage(user!.photoURL!) : null,
                child: user?.photoURL == null ? Icon(Icons.person, size: 50, color: theme.primaryColor) : null,
              ),
            ),
            const SizedBox(height: 16),
            Text(
              user?.displayName ?? 'Arijeet Mukherjee',
              style: TextStyle(fontSize: 24, fontWeight: FontWeight.bold, color: textColor),
            ),
            const SizedBox(height: 8),
            Text(
              user?.email ?? 'arijeet.mukherjee3108@gmail.com',
              style: TextStyle(fontSize: 14, color: subTextColor),
            ),
            const SizedBox(height: 4),
            Text(
              _phoneNumber,
              style: TextStyle(fontSize: 14, color: subTextColor),
            ),
            const SizedBox(height: 32),

            // Total Screenings Card
            Container(
              width: double.infinity,
              padding: const EdgeInsets.symmetric(vertical: 24),
              decoration: BoxDecoration(
                color: cardColor,
                borderRadius: BorderRadius.circular(16),
                border: Border.all(color: borderColor),
              ),
              child: Column(
                children: [
                  Text(
                    '$_totalScreenings',
                    style: const TextStyle(
                      fontSize: 28,
                      fontWeight: FontWeight.bold,
                      color: Color(0xFF4D6B4B),
                    ),
                  ),
                  const SizedBox(height: 8),
                  Text(
                    'Total Screenings',
                    style: TextStyle(fontSize: 14, color: subTextColor),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 16),

            // Health Profile (Edit Mode)
            Container(
              decoration: BoxDecoration(
                color: cardColor,
                borderRadius: BorderRadius.circular(16),
                border: Border.all(color: borderColor),
              ),
              child: ListTile(
                contentPadding:
                    const EdgeInsets.symmetric(horizontal: 18, vertical: 8),
                leading: Container(
                  width: 42,
                  height: 42,
                  decoration: BoxDecoration(
                    color: const Color(0xFFECEFD9),
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: const Icon(
                    Icons.monitor_heart_rounded,
                    color: Color(0xFF4D6B4B),
                    size: 22,
                  ),
                ),
                title: Text(
                  'Health Profile',
                  style: TextStyle(
                    color: textColor,
                    fontSize: 15,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                subtitle: Text(
                  'Personal details, allergies & health conditions',
                  style: TextStyle(
                    color: subTextColor,
                    fontSize: 12.5,
                  ),
                ),
                trailing: Icon(
                  Icons.chevron_right_rounded,
                  color: subTextColor,
                ),
                onTap: () async {
                  final updated = await Navigator.push<bool>(
                    context,
                    CareSensePageRoute(
                      builder: (context) => const ProfileEditScreen(
                        isEditMode: true,
                      ),
                    ),
                  );
                  if (updated == true) {
                    _loadProfileData();
                  }
                },
              ),
            ),
            const SizedBox(height: 16),

            // Settings List
            Container(
              decoration: BoxDecoration(
                color: cardColor,
                borderRadius: BorderRadius.circular(16),
                border: Border.all(color: borderColor),
              ),
              child: SwitchListTile(
                contentPadding: const EdgeInsets.symmetric(horizontal: 20, vertical: 8),
                secondary: Container(
                  padding: const EdgeInsets.all(8),
                  decoration: const BoxDecoration(
                    color: Color(0xFFECEFD9),
                    shape: BoxShape.circle,
                  ),
                  child: const Icon(Icons.dark_mode, color: Color(0xFF4D6B4B), size: 20),
                ),
                title: Text('Dark Mode', style: TextStyle(color: textColor, fontWeight: FontWeight.bold)),
                subtitle: Text('Switch to a darker theme', style: TextStyle(color: subTextColor, fontSize: 12)),
                value: _isDarkMode,
                activeThumbColor: const Color(0xFF789575),
                onChanged: (bool value) {
                  setState(() {
                    _isDarkMode = value;
                  });
                  themeNotifier.value = value ? ThemeMode.dark : ThemeMode.light;
                },
              ),
            ),
            const SizedBox(height: 16),

            // Screening History
            _buildActionCard(
              icon: Icons.history,
              color: const Color(0xFF4D6B4B),
              title: 'Screening History',
              subtitle: 'View your past skin assessments',
              textColor: textColor,
              subTextColor: subTextColor,
              cardColor: cardColor,
              onTap: () async {
                await Navigator.push(
                  context,
                  CareSensePageRoute(builder: (context) => const HistoryScreen()),
                );
                _loadProfileData();
              },
            ),
            const SizedBox(height: 16),

            // Prescription History
            _buildActionCard(
              icon: Icons.receipt_long,
              color: const Color(0xFF4D6B4B),
              title: 'Prescription History',
              subtitle: 'View your uploaded medications',
              textColor: textColor,
              subTextColor: subTextColor,
              cardColor: cardColor,
              onTap: () {
                Navigator.push(
                  context,
                  CareSensePageRoute(builder: (context) => const PrescriptionHistoryScreen()),
                );
              },
            ),
            const SizedBox(height: 16),

            // Delete My Data (Privacy Control)
            SizedBox(
              width: double.infinity,
              height: 52,
              child: OutlinedButton.icon(
                onPressed: _isDeletingData ? null : _confirmAndDeleteAllData,
                icon: _isDeletingData
                    ? const SizedBox(
                        width: 18,
                        height: 18,
                        child: CircularProgressIndicator(
                          strokeWidth: 2,
                          color: Color(0xFFB84A4A),
                        ),
                      )
                    : const Icon(Icons.delete_forever_rounded),
                label: Text(
                  _isDeletingData ? 'Deleting Data...' : 'Delete My Data',
                  style: const TextStyle(fontSize: 15, fontWeight: FontWeight.bold),
                ),
                style: OutlinedButton.styleFrom(
                  foregroundColor: const Color(0xFFB84A4A),
                  side: BorderSide(color: const Color(0xFFB84A4A).withValues(alpha: 0.6)),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(16),
                  ),
                ),
              ),
            ),
            const SizedBox(height: 16),

            // Sign Out Button
            SizedBox(
              width: double.infinity,
              height: 56,
              child: ElevatedButton(
                onPressed: () => _logout(context),
                style: ElevatedButton.styleFrom(
                  backgroundColor: const Color(0xFFB84A4A).withValues(alpha: 0.12),
                  foregroundColor: const Color(0xFFB84A4A),
                  elevation: 0,
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(16),
                  ),
                ),
                child: const Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Icon(Icons.logout),
                    SizedBox(width: 8),
                    Text('Sign Out', style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold)),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 24),
          ],
        ),
      ),
    );
  }

  Widget _buildActionCard({
    required IconData icon,
    required Color color,
    required String title,
    required String subtitle,
    required Color textColor,
    required Color? subTextColor,
    required Color cardColor,
    required VoidCallback onTap,
  }) {
    return Container(
      decoration: BoxDecoration(
        color: cardColor,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: const Color(0xFFD4DAC2)),
      ),
      child: ListTile(
        contentPadding: const EdgeInsets.symmetric(horizontal: 20, vertical: 8),
        leading: Container(
          padding: const EdgeInsets.all(8),
          decoration: const BoxDecoration(
            color: Color(0xFFECEFD9),
            shape: BoxShape.circle,
          ),
          child: Icon(icon, color: color, size: 20),
        ),
        title: Text(title, style: TextStyle(color: textColor, fontWeight: FontWeight.bold)),
        subtitle: Text(subtitle, style: TextStyle(color: subTextColor, fontSize: 12)),
        trailing: Icon(Icons.chevron_right, color: subTextColor),
        onTap: onTap,
      ),
    );
  }
}