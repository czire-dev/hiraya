import 'package:flutter/material.dart';

const _studentPrograms = {
  'IT & Engineering': [
    'BS in Computer Science (BSCS)',
    'BS in Information Technology (BSIT)',
    'BS in Computer Engineering (BSCpE)',
  ],
  'Business & Accountancy': [
    'BS in Business Administration (BSBA)',
    'BS in Accounting Information System (BSAIS)',
    'BS in Accountancy (BSA)',
  ],
  'Hospitality & Tourism': [
    'BS in Hospitality Management (BSHM)',
    'BS in Tourism Management (BSTM)',
  ],
  'Arts & Sciences': [
    'Bachelor of Multimedia Arts (BMMA)',
    'BA in Communication (BACOMM)',
  ],
};

const _instructorDepartments = [
  'IT Department',
  'Business & Accountancy',
  'Hospitality & Tourism',
  'Arts & Sciences',
];

const administrationDepartment = 'Administration';

Iterable<String> _choicesFor(String role) => switch (role) {
  'student' => _studentPrograms.values.expand((programs) => programs),
  'instructor' => _instructorDepartments,
  'admin' => const [administrationDepartment],
  _ => const [],
};

String _normalize(String value) =>
    value.trim().toLowerCase().replaceAll(RegExp(r'\s+'), ' ');

String? recognizedMemberDepartment(String role, String? stored) {
  if (stored == null) return null;
  final value = _normalize(stored);
  for (final choice in _choicesFor(role)) {
    final normalized = _normalize(choice);
    if (value == normalized) return choice;
    if (role != 'student') continue;

    final program = normalized.split(' (');
    final abbreviation = program[1].substring(0, program[1].length - 1);
    final title = program[0];
    final legacyTitle = title.replaceFirst(' in ', ' ');
    if (value == title ||
        value == legacyTitle ||
        value == abbreviation ||
        value == '$legacyTitle ($abbreviation)') {
      return choice;
    }
  }
  return null;
}

class MemberDepartmentField extends StatelessWidget {
  const MemberDepartmentField({
    super.key,
    required this.role,
    required this.selection,
    required this.onChanged,
    this.originalValue,
  });

  final String role;
  final String? selection;
  final ValueChanged<String?>? onChanged;
  final String? originalValue;

  @override
  Widget build(BuildContext context) {
    final isStudent = role == 'student';
    final choices = _choicesFor(role);
    final label = isStudent ? 'Program' : 'Department';
    final original = originalValue?.trim();
    final unrecognized =
        original != null &&
        original.isNotEmpty &&
        recognizedMemberDepartment(role, original) == null;
    final field = DropdownButtonFormField<String>(
      key: ValueKey(role),
      initialValue: choices.contains(selection) ? selection : null,
      isExpanded: true,
      isDense: false,
      itemHeight: null,
      decoration: InputDecoration(labelText: '$label (required)'),
      hint: Text(isStudent ? 'Select a program' : 'Select a department'),
      items: [
        if (isStudent)
          for (final group in _studentPrograms.entries) ...[
            DropdownMenuItem<String>(
              value: group.key,
              enabled: false,
              child: Semantics(
                header: true,
                child: Text(
                  group.key,
                  style: Theme.of(context).textTheme.labelLarge,
                ),
              ),
            ),
            for (final program in group.value) _option(program),
          ]
        else
          for (final department in choices) _option(department),
      ],
      onChanged: onChanged,
      validator: (value) => choices.contains(value)
          ? null
          : isStudent
          ? 'Choose a program.'
          : 'Choose a department.',
    );
    if (!unrecognized) return field;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        field,
        const SizedBox(height: 4),
        Text('Current value: $original'),
      ],
    );
  }

  DropdownMenuItem<String> _option(String value) => DropdownMenuItem<String>(
    value: value,
    child: Text(value, maxLines: 2, overflow: TextOverflow.ellipsis),
  );
}
