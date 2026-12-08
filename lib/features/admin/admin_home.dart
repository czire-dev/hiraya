import 'dart:convert';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:flutter/foundation.dart'
    show TargetPlatform, defaultTargetPlatform, kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;
import 'package:provider/provider.dart';

import '../../state/app_state.dart';
import 'member_department_field.dart';

typedef MemberAdminRequest =
    Future<Map<String, dynamic>> Function(
      String endpoint,
      Map<String, String> payload,
    );

FirebaseApp _activeFirebaseApp() {
  for (final app in Firebase.apps) {
    if (app.name == 'hiraya-emulator') return app;
  }
  return Firebase.app();
}

String _adminApiBaseUrl() {
  const configured = String.fromEnvironment('MEMBER_ADMIN_API_URL');
  if (configured.isNotEmpty) return configured;
  if (!kIsWeb && defaultTargetPlatform == TargetPlatform.android) {
    return 'http://10.0.2.2:8787';
  }
  return 'http://127.0.0.1:8787';
}

String? _validateMemberName(String? value) {
  final name = value?.trim() ?? '';
  if (name.isEmpty) return 'Enter a name.';
  if (name.length > 120) return 'Name must be 120 characters or fewer.';
  return null;
}

Future<Map<String, dynamic>> _postAdminRequest(
  FirebaseAuth auth,
  String endpoint,
  Map<String, String> payload,
) async {
  final user = auth.currentUser;
  if (user == null) {
    throw StateError('Your admin session has ended. Sign in again.');
  }
  final token = await user.getIdToken();
  if (token == null) {
    throw StateError('Could not verify your admin session. Sign in again.');
  }

  final http.Response response;
  try {
    response = await http.post(
      Uri.parse('${_adminApiBaseUrl()}$endpoint'),
      headers: {
        'Authorization': 'Bearer $token',
        'Content-Type': 'application/json',
      },
      body: jsonEncode(payload),
    );
  } on http.ClientException {
    throw StateError(
      'Could not reach the member service at ${_adminApiBaseUrl()}. '
      'Start tools/admin_api.mjs and, if using Flutter web, set '
      'CORS_ORIGIN to the app origin.',
    );
  }

  final result = jsonDecode(response.body);
  if (response.statusCode < 200 || response.statusCode >= 300) {
    throw StateError(
      result is Map<String, dynamic> && result['error'] is String
          ? result['error'] as String
          : 'The admin service rejected the request.',
    );
  }
  if (result is! Map<String, dynamic>) {
    throw StateError('The admin service returned an invalid response.');
  }
  return result;
}

String _adminRequestError(Object error) =>
    error is StateError ? error.message : 'Could not complete the request.';

class AdminHome extends StatelessWidget {
  const AdminHome({super.key});

  @override
  Widget build(BuildContext context) {
    if (Firebase.apps.isEmpty) {
      return Scaffold(
        appBar: AppBar(
          title: const Text('Administration'),
          actions: [
            TextButton(
              onPressed: context.read<AppState>().logout,
              child: const Text('Sign out'),
            ),
          ],
        ),
        body: const Center(
          child: Text('Connect Firebase to use the administration tools.'),
        ),
      );
    }
    final app = _activeFirebaseApp();
    final auth = FirebaseAuth.instanceFor(app: app);
    final firestore = FirebaseFirestore.instanceFor(app: app);

    return DefaultTabController(
      length: 2,
      child: Scaffold(
        appBar: AppBar(
          title: const Text('Administration'),
          actions: [
            TextButton(
              onPressed: context.read<AppState>().logout,
              child: const Text('Sign out'),
            ),
          ],
          bottom: const TabBar(
            tabs: [
              Tab(text: 'Members', icon: Icon(Icons.people_outline)),
              Tab(text: 'Consultations', icon: Icon(Icons.event_note_outlined)),
            ],
          ),
        ),
        body: TabBarView(
          children: [
            _MembersTab(auth: auth, firestore: firestore),
            _ConsultationsTab(firestore: firestore),
          ],
        ),
      ),
    );
  }
}

class _MembersTab extends StatefulWidget {
  const _MembersTab({required this.auth, required this.firestore});

  final FirebaseAuth auth;
  final FirebaseFirestore firestore;

  @override
  State<_MembersTab> createState() => _MembersTabState();
}

class _MembersTabState extends State<_MembersTab> {
  late final _members = widget.firestore.collection('users').snapshots();
  bool _showInactive = false;

  Future<void> _openProvisionDialog(
    BuildContext context, {
    required bool createAdmin,
  }) async {
    if (createAdmin) {
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: const Text('Create administrator account?'),
          content: const Text(
            'This account will have administrator access. Use this separate action only when another admin is required.',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: const Text('Continue'),
            ),
          ],
        ),
      );
      if (confirmed != true || !context.mounted) return;
    }

    await showDialog<void>(
      context: context,
      builder: (context) => ProvisionMemberDialog(
        createAdmin: createAdmin,
        request: (endpoint, payload) =>
            _postAdminRequest(widget.auth, endpoint, payload),
      ),
    );
  }

  Future<void> _changeStatus(
    String profileId,
    String label,
    bool restore,
  ) async {
    final completed = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (context) => _MemberStatusDialog(
        auth: widget.auth,
        profileId: profileId,
        label: label,
        restore: restore,
      ),
    );
    if (completed != true || !mounted) return;

    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          restore ? '$label was restored.' : '$label was deactivated.',
        ),
      ),
    );
  }

  @override
  Widget build(
    BuildContext context,
  ) => StreamBuilder<QuerySnapshot<Map<String, dynamic>>>(
    stream: _members,
    builder: (context, snapshot) {
      if (snapshot.hasError) {
        return _LoadError(message: 'Could not load members: ${snapshot.error}');
      }
      if (!snapshot.hasData) {
        return const Center(child: CircularProgressIndicator());
      }
      final members =
          snapshot.data!.docs
              .where(
                (member) => (member.data()['active'] == false) == _showInactive,
              )
              .toList()
            ..sort((a, b) {
              final aName = a.data()['name'] as String? ?? '';
              final bName = b.data()['name'] as String? ?? '';
              return aName.toLowerCase().compareTo(bName.toLowerCase());
            });

      return ListView(
        padding: const EdgeInsets.all(16),
        children: [
          Wrap(
            spacing: 12,
            runSpacing: 8,
            children: [
              FilledButton.icon(
                onPressed: () =>
                    _openProvisionDialog(context, createAdmin: false),
                icon: const Icon(Icons.person_add_alt_1),
                label: const Text('Add member'),
              ),
              OutlinedButton.icon(
                onPressed: () =>
                    _openProvisionDialog(context, createAdmin: true),
                icon: const Icon(Icons.admin_panel_settings_outlined),
                label: const Text('Add admin (restricted)'),
              ),
            ],
          ),
          const SizedBox(height: 16),
          Wrap(
            spacing: 8,
            children: [
              ChoiceChip(
                label: const Text('Active'),
                selected: !_showInactive,
                onSelected: (_) => setState(() => _showInactive = false),
              ),
              ChoiceChip(
                label: const Text('Inactive'),
                selected: _showInactive,
                onSelected: (_) => setState(() => _showInactive = true),
              ),
            ],
          ),
          const SizedBox(height: 8),
          if (members.isEmpty)
            Card(
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Text(
                  _showInactive ? 'No inactive members.' : 'No active members.',
                ),
              ),
            )
          else
            for (final member in members)
              _MemberCard(
                auth: widget.auth,
                profileId: member.id,
                data: member.data(),
                onChangeStatus: member.id == context.read<AppState>().user?.id
                    ? null
                    : (label, restore) =>
                          _changeStatus(member.id, label, restore),
              ),
        ],
      );
    },
  );
}

class _MemberCard extends StatelessWidget {
  const _MemberCard({
    required this.auth,
    required this.profileId,
    required this.data,
    required this.onChangeStatus,
  });

  final FirebaseAuth auth;
  final String profileId;
  final Map<String, dynamic> data;
  final void Function(String label, bool restore)? onChangeStatus;

  @override
  Widget build(BuildContext context) {
    final rawRole = data['role'] as String?;
    final role = rawRole == null || rawRole.isEmpty ? 'unknown' : rawRole;
    final active = data['active'] != false;
    final pending = data['accountStatusChange'];
    final restore =
        pending == 'restore' || (!active && pending != 'deactivate');
    final statusAction = restore ? 'Restore' : 'Deactivate';
    final statusLabel = switch (pending) {
      'deactivate' => 'Deactivation pending',
      'restore' => 'Restoration pending',
      _ => active ? 'Active' : 'Inactive',
    };
    final name = data['name'] as String? ?? '';
    final label = name.isEmpty ? 'Unnamed member' : name;
    final department = data['department'] as String? ?? '';
    return Card(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          ListTile(
            leading: CircleAvatar(
              child: Icon(
                role == 'admin'
                    ? Icons.admin_panel_settings
                    : Icons.person_outline,
              ),
            ),
            title: Text(label),
            subtitle: Text(
              '${role[0].toUpperCase()}${role.substring(1)}'
              '${department.isNotEmpty ? ' · $department' : ''}'
              '\nProfile: $profileId',
            ),
            isThreeLine: true,
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
            child: Wrap(
              spacing: 8,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                Chip(label: Text(statusLabel)),
                TextButton(
                  onPressed: () => showDialog<void>(
                    context: context,
                    barrierDismissible: false,
                    builder: (context) => EditMemberDialog(
                      request: (endpoint, payload) =>
                          _postAdminRequest(auth, endpoint, payload),
                      profileId: profileId,
                      name: name,
                      label: label,
                      role: role,
                      department: department,
                    ),
                  ),
                  child: Text('Edit', semanticsLabel: 'Edit $label'),
                ),
                if (onChangeStatus case final changeStatus?)
                  TextButton(
                    onPressed: () => changeStatus(label, restore),
                    child: Text(
                      pending == null ? statusAction : 'Retry $statusAction',
                    ),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _MemberStatusDialog extends StatefulWidget {
  const _MemberStatusDialog({
    required this.auth,
    required this.profileId,
    required this.label,
    required this.restore,
  });

  final FirebaseAuth auth;
  final String profileId;
  final String label;
  final bool restore;

  @override
  State<_MemberStatusDialog> createState() => _MemberStatusDialogState();
}

class _MemberStatusDialogState extends State<_MemberStatusDialog> {
  bool _busy = false;
  String? _error;

  Future<void> _submit() async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final action = widget.restore ? 'restore' : 'deactivate';
      final result = await _postAdminRequest(
        widget.auth,
        '/api/members/$action',
        {'profileId': widget.profileId},
      );
      if (result['profileId'] != widget.profileId ||
          result['active'] != widget.restore) {
        throw StateError('The admin service returned an invalid response.');
      }
      if (mounted) Navigator.pop(context, true);
    } catch (error) {
      if (mounted) {
        setState(() {
          _busy = false;
          _error = _adminRequestError(error);
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final action = widget.restore ? 'Restore' : 'Deactivate';
    return PopScope(
      canPop: !_busy,
      child: AlertDialog(
        scrollable: true,
        title: Text('$action ${widget.label}?'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              widget.restore
                  ? '${widget.label} will regain access with the same sign-in account.'
                  : '${widget.label} will lose access to HIRAYA. Their consultation history will be kept.',
            ),
            if (_error case final message?) ...[
              const SizedBox(height: 12),
              Text(
                message,
                style: TextStyle(color: Theme.of(context).colorScheme.error),
              ),
            ],
          ],
        ),
        actions: [
          TextButton(
            onPressed: _busy ? null : () => Navigator.pop(context),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: _busy ? null : _submit,
            child: Text(
              _busy
                  ? 'Please wait…'
                  : _error == null
                  ? action
                  : 'Retry',
            ),
          ),
        ],
      ),
    );
  }
}

class EditMemberDialog extends StatefulWidget {
  const EditMemberDialog({
    super.key,
    required this.request,
    required this.profileId,
    required this.name,
    required this.label,
    required this.role,
    required this.department,
  });

  final MemberAdminRequest request;
  final String profileId;
  final String name;
  final String label;
  final String role;
  final String department;

  @override
  State<EditMemberDialog> createState() => _EditMemberDialogState();
}

class _EditMemberDialogState extends State<EditMemberDialog> {
  final _formKey = GlobalKey<FormState>();
  late final _name = TextEditingController(text: widget.name);
  late final _originalSelection = recognizedMemberDepartment(
    widget.role,
    widget.department,
  );
  late String? _department = _originalSelection;
  bool _busy = false;
  String? _error;

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    if (_busy || !_formKey.currentState!.validate()) return;

    final name = _name.text.trim();
    final changes = <String, String>{
      if (name != widget.name.trim()) 'name': name,
      if (_department != _originalSelection) 'department': _department!,
    };
    if (changes.isEmpty) {
      Navigator.pop(context);
      return;
    }

    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final result = await widget.request('/api/members/update', {
        'profileId': widget.profileId,
        ...changes,
      });
      if (result['profileId'] != widget.profileId) {
        throw StateError('The admin service returned an invalid response.');
      }
      if (mounted) Navigator.pop(context);
    } catch (error) {
      if (mounted) {
        setState(() {
          _busy = false;
          _error = _adminRequestError(error);
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) => PopScope(
    canPop: !_busy,
    child: AlertDialog(
      scrollable: true,
      title: Text('Edit ${widget.label}'),
      content: SizedBox(
        width: 440,
        child: Form(
          key: _formKey,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('Profile: ${widget.profileId}'),
              Text(
                'Role: ${widget.role[0].toUpperCase()}${widget.role.substring(1)}',
              ),
              const SizedBox(height: 12),
              TextFormField(
                controller: _name,
                enabled: !_busy,
                textCapitalization: TextCapitalization.words,
                decoration: const InputDecoration(labelText: 'Name'),
                validator: _validateMemberName,
              ),
              const SizedBox(height: 12),
              MemberDepartmentField(
                role: widget.role,
                selection: _department,
                originalValue: widget.department,
                onChanged: _busy
                    ? null
                    : (value) => setState(() => _department = value),
              ),
              if (_error case final message?) ...[
                const SizedBox(height: 12),
                Text(
                  message,
                  style: TextStyle(color: Theme.of(context).colorScheme.error),
                ),
              ],
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: _busy ? null : () => Navigator.pop(context),
          child: const Text('Cancel'),
        ),
        FilledButton(
          onPressed: _busy ? null : _save,
          child: Text(_busy ? 'Saving…' : 'Save'),
        ),
      ],
    ),
  );
}

class ProvisionMemberDialog extends StatefulWidget {
  const ProvisionMemberDialog({
    super.key,
    required this.request,
    required this.createAdmin,
  });

  final MemberAdminRequest request;
  final bool createAdmin;

  @override
  State<ProvisionMemberDialog> createState() => _ProvisionMemberDialogState();
}

class _ProvisionMemberDialogState extends State<ProvisionMemberDialog> {
  final _formKey = GlobalKey<FormState>();
  final _name = TextEditingController();
  final _email = TextEditingController();
  late String _role = widget.createAdmin ? 'admin' : 'student';
  late String? _department = widget.createAdmin
      ? administrationDepartment
      : null;
  String? _error;
  String? _createdEmail;
  String? _profileId;
  String? _passwordResetLink;
  bool _emailSent = false;
  bool _busy = false;

  @override
  void dispose() {
    _name.dispose();
    _email.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    if (_busy || !_formKey.currentState!.validate()) return;
    setState(() {
      _busy = true;
      _error = null;
    });

    try {
      final endpoint = widget.createAdmin ? '/api/admins' : '/api/members';
      final payload = <String, String>{
        'name': _name.text.trim(),
        'email': _email.text.trim(),
        'department': _department!,
        if (!widget.createAdmin) 'role': _role,
      };
      final result = await widget.request(endpoint, payload);
      if (result['email'] is! String ||
          result['profileId'] is! String ||
          result['emailSent'] is! bool ||
          result['passwordResetLink'] is! String) {
        throw StateError('The admin service returned an invalid response.');
      }
      if (mounted) {
        setState(() {
          _createdEmail = result['email'] as String;
          _profileId = result['profileId'] as String;
          _passwordResetLink = result['passwordResetLink'] as String;
          _emailSent = result['emailSent'] as bool;
        });
      }
    } catch (error) {
      if (mounted) {
        setState(() => _error = _adminRequestError(error));
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final title = widget.createAdmin ? 'Create admin account' : 'Add member';
    return AlertDialog(
      title: Text(_createdEmail == null ? title : 'Account created'),
      content: SizedBox(
        width: 440,
        child: _createdEmail == null
            ? Form(
                key: _formKey,
                child: SingleChildScrollView(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      TextFormField(
                        controller: _name,
                        enabled: !_busy,
                        textCapitalization: TextCapitalization.words,
                        decoration: const InputDecoration(labelText: 'Name'),
                        validator: _validateMemberName,
                      ),
                      const SizedBox(height: 12),
                      TextFormField(
                        controller: _email,
                        enabled: !_busy,
                        keyboardType: TextInputType.emailAddress,
                        decoration: const InputDecoration(labelText: 'Email'),
                        validator: (value) =>
                            RegExp(
                              r'^[^\s@]+@[^\s@]+\.[^\s@]+$',
                            ).hasMatch(value?.trim() ?? '')
                            ? null
                            : 'Enter a valid email address.',
                      ),
                      if (!widget.createAdmin) ...[
                        const SizedBox(height: 12),
                        DropdownButtonFormField<String>(
                          initialValue: _role,
                          decoration: const InputDecoration(labelText: 'Role'),
                          items: const [
                            DropdownMenuItem(
                              value: 'student',
                              child: Text('Student'),
                            ),
                            DropdownMenuItem(
                              value: 'instructor',
                              child: Text('Instructor'),
                            ),
                          ],
                          onChanged: _busy
                              ? null
                              : (value) {
                                  if (value != null && value != _role) {
                                    setState(() {
                                      _role = value;
                                      _department = recognizedMemberDepartment(
                                        value,
                                        _department,
                                      );
                                    });
                                  }
                                },
                        ),
                      ] else
                        const Padding(
                          padding: EdgeInsets.only(top: 12),
                          child: Align(
                            alignment: Alignment.centerLeft,
                            child: Text('Role: Administrator'),
                          ),
                        ),
                      const SizedBox(height: 12),
                      MemberDepartmentField(
                        role: _role,
                        selection: _department,
                        onChanged: _busy
                            ? null
                            : (value) => setState(() => _department = value),
                      ),
                      if (_error case final message?) ...[
                        const SizedBox(height: 12),
                        Align(
                          alignment: Alignment.centerLeft,
                          child: Text(
                            message,
                            style: TextStyle(
                              color: Theme.of(context).colorScheme.error,
                            ),
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
              )
            : Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    _emailSent
                        ? 'A setup email was sent to $_createdEmail. They can use its link to set their password and complete account setup.'
                        : 'The account was created, but the setup email could not be sent. Share this link with the member so they can set their password.',
                  ),
                  const SizedBox(height: 12),
                  Text('Email: $_createdEmail'),
                  Text('Profile ID: $_profileId'),
                  if (!_emailSent) ...[
                    const SizedBox(height: 12),
                    SelectableText(_passwordResetLink!),
                    Align(
                      alignment: Alignment.centerRight,
                      child: TextButton.icon(
                        onPressed: () async {
                          await Clipboard.setData(
                            ClipboardData(text: _passwordResetLink!),
                          );
                          if (context.mounted) {
                            ScaffoldMessenger.of(context).showSnackBar(
                              const SnackBar(
                                content: Text('Reset link copied.'),
                              ),
                            );
                          }
                        },
                        icon: const Icon(Icons.copy),
                        label: const Text('Copy link'),
                      ),
                    ),
                  ],
                ],
              ),
      ),
      actions: _createdEmail == null
          ? [
              TextButton(
                onPressed: _busy ? null : () => Navigator.pop(context),
                child: const Text('Cancel'),
              ),
              FilledButton(
                onPressed: _busy ? null : _submit,
                child: Text(_busy ? 'Creating…' : 'Create'),
              ),
            ]
          : [
              FilledButton(
                onPressed: () => Navigator.pop<void>(context),
                child: const Text('Done'),
              ),
            ],
    );
  }
}

class _ConsultationsTab extends StatelessWidget {
  const _ConsultationsTab({required this.firestore});

  final FirebaseFirestore firestore;

  @override
  Widget build(
    BuildContext context,
  ) => StreamBuilder<QuerySnapshot<Map<String, dynamic>>>(
    stream: firestore
        .collection('bookings')
        .orderBy('createdAt', descending: true)
        .snapshots(),
    builder: (context, bookingSnapshot) {
      if (bookingSnapshot.hasError) {
        return _LoadError(
          message:
              'Could not load consultations. Check the admin booking-read rule: ${bookingSnapshot.error}',
        );
      }
      if (!bookingSnapshot.hasData) {
        return const Center(child: CircularProgressIndicator());
      }
      return StreamBuilder<QuerySnapshot<Map<String, dynamic>>>(
        stream: firestore.collection('users').snapshots(),
        builder: (context, userSnapshot) {
          if (userSnapshot.hasError) {
            return _LoadError(
              message: 'Could not load member names: ${userSnapshot.error}',
            );
          }
          if (!userSnapshot.hasData) {
            return const Center(child: CircularProgressIndicator());
          }
          return StreamBuilder<QuerySnapshot<Map<String, dynamic>>>(
            stream: firestore.collection('slots').snapshots(),
            builder: (context, slotSnapshot) {
              if (slotSnapshot.hasError) {
                return _LoadError(
                  message:
                      'Could not load consultation schedules: ${slotSnapshot.error}',
                );
              }
              if (!slotSnapshot.hasData) {
                return const Center(child: CircularProgressIndicator());
              }

              final users = {
                for (final doc in userSnapshot.data!.docs) doc.id: doc.data(),
              };
              final slots = {
                for (final doc in slotSnapshot.data!.docs) doc.id: doc.data(),
              };
              final bookings = bookingSnapshot.data!.docs;
              if (bookings.isEmpty) {
                return const Center(child: Text('No consultations found.'));
              }

              return ListView.builder(
                padding: const EdgeInsets.all(16),
                itemCount: bookings.length,
                itemBuilder: (context, index) {
                  final booking = bookings[index].data();
                  final studentId = booking['studentId'] as String? ?? '';
                  final instructorId = booking['instructorId'] as String? ?? '';
                  final slotId = booking['slotId'] as String? ?? '';
                  final student =
                      users[studentId]?['name'] as String? ?? 'Unknown student';
                  final instructor =
                      users[instructorId]?['name'] as String? ??
                      'Unknown instructor';
                  final slot = slots[slotId];
                  final start = (slot?['start'] as Timestamp?)?.toDate();
                  final end = (slot?['end'] as Timestamp?)?.toDate();
                  final schedule = start == null || end == null
                      ? 'Schedule unavailable'
                      : _formatSchedule(context, start, end);

                  return Card(
                    child: Padding(
                      padding: const EdgeInsets.all(16),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            'Student: $student',
                            style: Theme.of(context).textTheme.titleMedium,
                          ),
                          const SizedBox(height: 4),
                          Text('Instructor: $instructor'),
                          const SizedBox(height: 4),
                          Text('Schedule: $schedule'),
                          const SizedBox(height: 8),
                          Chip(label: Text(_statusLabel(booking['status']))),
                        ],
                      ),
                    ),
                  );
                },
              );
            },
          );
        },
      );
    },
  );
}

String _formatSchedule(BuildContext context, DateTime start, DateTime end) {
  final localStart = start.toLocal();
  final localEnd = end.toLocal();
  final localizations = MaterialLocalizations.of(context);
  final date = localizations.formatMediumDate(localStart);
  final startTime = localizations.formatTimeOfDay(
    TimeOfDay.fromDateTime(localStart),
  );
  final endTime = localizations.formatTimeOfDay(
    TimeOfDay.fromDateTime(localEnd),
  );
  return '$date, $startTime–$endTime';
}

String _statusLabel(Object? value) {
  if (value is! String || value.isEmpty) return 'Unknown status';
  return switch (value) {
    'cancelRequested' => 'Cancellation requested',
    'changeRequested' => 'Change requested',
    _ => '${value[0].toUpperCase()}${value.substring(1)}',
  };
}

class _LoadError extends StatelessWidget {
  const _LoadError({required this.message});

  final String message;

  @override
  Widget build(BuildContext context) => Center(
    child: Padding(
      padding: const EdgeInsets.all(24),
      child: SelectableText(message),
    ),
  );
}
