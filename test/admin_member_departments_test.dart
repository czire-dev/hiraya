import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hiraya/features/admin/admin_home.dart';
import 'package:hiraya/features/admin/member_department_field.dart';

final departmentField = find.descendant(
  of: find.byType(MemberDepartmentField),
  matching: find.byType(DropdownButtonFormField<String>),
);

Future<void> openDialog(WidgetTester tester, Widget dialog) async {
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: Builder(
          builder: (context) => TextButton(
            onPressed: () =>
                showDialog<void>(context: context, builder: (_) => dialog),
            child: const Text('Open form'),
          ),
        ),
      ),
    ),
  );
  await tester.tap(find.text('Open form'));
  await tester.pumpAndSettle();
}

Future<void> choose(WidgetTester tester, Finder field, String option) async {
  await tester.ensureVisible(field);
  await tester.tap(field);
  await tester.pumpAndSettle();
  await tester.tap(find.text(option).last);
  await tester.pumpAndSettle();
}

Future<void> press(WidgetTester tester, String button) async {
  await tester.tap(find.text(button));
  await tester.pumpAndSettle();
}

String? selectedDepartment(WidgetTester tester) =>
    tester.state<FormFieldState<String>>(departmentField).value;

Map<String, dynamic> createdAccount(Map<String, String> payload) => {
  'profileId': 'new-member',
  'email': payload['email'],
  'emailSent': true,
  'passwordResetLink': 'https://example.test/setup',
};

void main() {
  testWidgets('Add member requires a choice and clears it on role change', (
    tester,
  ) async {
    final requests = <Map<String, String>>[];
    await openDialog(
      tester,
      ProvisionMemberDialog(
        createAdmin: false,
        request: (endpoint, payload) async {
          expect(endpoint, '/api/members');
          requests.add(payload);
          return createdAccount(payload);
        },
      ),
    );
    await tester.enterText(find.widgetWithText(TextFormField, 'Name'), 'Ana');
    await tester.enterText(
      find.widgetWithText(TextFormField, 'Email'),
      'ana@example.test',
    );
    expect(find.text('Program (required)'), findsOneWidget);
    expect(find.text('Select a program'), findsOneWidget);
    final menu = tester.widget<DropdownButtonFormField<String>>(
      departmentField,
    );
    expect(menu.onChanged, isNotNull);
    final dropdown = tester.widget<DropdownButton<String>>(
      find.descendant(
        of: departmentField,
        matching: find.byType(DropdownButton<String>),
      ),
    );
    expect(
      dropdown.items!.where((item) => !item.enabled).map((item) => item.value),
      [
        'IT & Engineering',
        'Business & Accountancy',
        'Hospitality & Tourism',
        'Arts & Sciences',
      ],
    );
    await press(tester, 'Create');
    expect(find.text('Choose a program.'), findsOneWidget);
    expect(requests, isEmpty);

    await choose(tester, departmentField, 'BS in Computer Science (BSCS)');
    expect(selectedDepartment(tester), 'BS in Computer Science (BSCS)');
    final role = find.widgetWithText(DropdownButtonFormField<String>, 'Role');
    await choose(tester, role, 'Instructor');
    expect(selectedDepartment(tester), isNull);
    expect(find.text('Department (required)'), findsOneWidget);
    expect(find.text('Select a department'), findsOneWidget);
    await press(tester, 'Create');
    expect(find.text('Choose a department.'), findsOneWidget);
    expect(requests, isEmpty);
    await choose(tester, departmentField, 'IT Department');
    await choose(tester, role, 'Student');
    expect(selectedDepartment(tester), isNull);
    await choose(tester, role, 'Instructor');
    await choose(tester, departmentField, 'IT Department');
    await press(tester, 'Create');
    expect(requests.single, {
      'name': 'Ana',
      'email': 'ana@example.test',
      'role': 'instructor',
      'department': 'IT Department',
    });
  });

  testWidgets('Restricted Add admin starts with Administration selected', (
    tester,
  ) async {
    await openDialog(
      tester,
      ProvisionMemberDialog(
        createAdmin: true,
        request: (endpoint, payload) async => createdAccount(payload),
      ),
    );
    expect(selectedDepartment(tester), 'Administration');
    expect(find.text('Department (required)'), findsOneWidget);
  });

  testWidgets('Edit prefills legacy BSIT and submits a name-only change', (
    tester,
  ) async {
    final requests = <Map<String, String>>[];
    await openDialog(
      tester,
      EditMemberDialog(
        request: (endpoint, payload) async {
          expect(endpoint, '/api/members/update');
          requests.add(payload);
          return {'profileId': 's1'};
        },
        profileId: 's1',
        name: 'Ana',
        label: 'Ana',
        role: 'student',
        department: 'BS Information Technology',
      ),
    );
    expect(selectedDepartment(tester), 'BS in Information Technology (BSIT)');
    expect(find.text('Role: Student'), findsOneWidget);
    expect(find.byType(DropdownButtonFormField<String>), findsOneWidget);
    expect(requests, isEmpty);
    await tester.enterText(
      find.widgetWithText(TextFormField, 'Name'),
      'Ana Cruz',
    );
    await press(tester, 'Save');
    expect(requests.single, {'profileId': 's1', 'name': 'Ana Cruz'});
  });

  testWidgets(
    'Edit shows an unknown value, requires a choice, and keeps it on failure',
    (tester) async {
      final requests = <Map<String, String>>[];
      await openDialog(
        tester,
        EditMemberDialog(
          request: (endpoint, payload) async {
            requests.add(payload);
            if (requests.length == 1) throw StateError('Save failed.');
            return {'profileId': 'i1'};
          },
          profileId: 'i1',
          name: 'Ben',
          label: 'Ben',
          role: 'instructor',
          department: 'Old department',
        ),
      );
      expect(selectedDepartment(tester), isNull);
      expect(find.text('Current value: Old department'), findsOneWidget);
      await press(tester, 'Save');
      expect(find.text('Choose a department.'), findsOneWidget);
      expect(find.text('Current value: Old department'), findsOneWidget);
      expect(requests, isEmpty);
      await choose(tester, departmentField, 'IT Department');
      await press(tester, 'Save');
      expect(find.text('Save failed.'), findsOneWidget);
      expect(selectedDepartment(tester), 'IT Department');
      await press(tester, 'Save');
      expect(
        requests,
        List.filled(2, {'profileId': 'i1', 'department': 'IT Department'}),
      );
    },
  );

  testWidgets('Cancel discards a choice for a profile with no department', (
    tester,
  ) async {
    await openDialog(
      tester,
      EditMemberDialog(
        request: (_, _) async =>
            throw TestFailure('Cancel should never call the API.'),
        profileId: 'a1',
        name: 'Cam',
        label: 'Cam',
        role: 'admin',
        department: '',
      ),
    );
    expect(selectedDepartment(tester), isNull);
    await choose(tester, departmentField, 'Administration');
    expect(selectedDepartment(tester), 'Administration');
    await press(tester, 'Cancel');
    expect(find.byType(EditMemberDialog), findsNothing);
  });
}
