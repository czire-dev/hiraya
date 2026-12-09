export const demoMembers = [
  ['mara-santos', 'Mara Santos', 'instructor', 'IT Department', [1, 3], 540],
  ['rafael-mendoza', 'Rafael Mendoza', 'instructor', 'Business & Accountancy', [2, 4], 780],
  ['elena-cruz', 'Elena Cruz', 'instructor', 'Arts & Sciences', [3, 5], 600],
  ['ana-villanueva', 'Ana Villanueva', 'student', 'BS in Information Technology (BSIT)'],
  ['ben-ramos', 'Ben Ramos', 'student', 'BS in Computer Science (BSCS)'],
  ['carla-mendoza', 'Carla Mendoza', 'student', 'BS in Accountancy (BSA)'],
  ['diego-reyes', 'Diego Reyes', 'student', 'BS in Business Administration (BSBA)'],
  ['sofia-garcia', 'Sofia Garcia', 'student', 'BA in Communication (BACOMM)'],
].map(([key, name, role, department, weekdays, startMinute]) => ({
  key, name, role, department, weekdays, startMinute,
  uid: `hiraya-demo-${key}`,
  profileId: `demo-${key}`,
  email: `${key}@demo.hiraya.test`,
}));

const dayMs = 86_400_000;
const manilaOffset = 8 * 60 * 60_000;
const slotMinutes = 30;
const dateFormat = new Intl.DateTimeFormat('sv-SE', { timeZone: 'Asia/Manila', dateStyle: 'short' });
const displayFormat = new Intl.DateTimeFormat('en-PH', {
  timeZone: 'Asia/Manila', dateStyle: 'medium', timeStyle: 'short',
});

export const manilaDate = (date = new Date()) => dateFormat.format(date);
export const displayManilaTime = (date) => displayFormat.format(date);

export function buildSeed(day) {
  const midnight = Date.parse(`${day}T00:00:00+08:00`);
  if (!Number.isFinite(midnight)) throw new Error('Expected a Manila calendar date (YYYY-MM-DD).');
  const docs = new Map();
  const starts = new Map();
  const members = new Map(demoMembers.map((member) => [member.key, member]));
  const matchingDays = (weekdays, direction, count) => {
    const days = [];
    for (let offset = direction; days.length < count; offset += direction) {
      const date = midnight + offset * dayMs;
      if (weekdays.includes(new Date(date + manilaOffset).getUTCDay())) days.push(date);
    }
    return days;
  };
  function putSlot(member, date, minute) {
    const start = new Date(date + minute * 60_000);
    const id = `demo-${member.key}-${manilaDate(start)}-${minute}`;
    docs.set(`slots/${id}`, {
      instructorId: member.profileId,
      start, end: new Date(start.getTime() + slotMinutes * 60_000),
      isLocked: false, inQueue: false,
    });
    return id;
  }

  for (const member of demoMembers) {
    const { profileId, uid, name, role, department, weekdays, startMinute } = member;
    const profile = { name, role, department, active: true };
    docs.set(`users/${profileId}`, profile);
    docs.set(`authProfiles/${uid}`, { profileId });
    if (!weekdays) continue;
    const endMinute = startMinute + 120;
    profile.availabilitySchedules = Object.fromEntries(weekdays.map((weekday) => [weekday, {
      isAvailable: true, startMinute, endMinute, slotMinutes,
    }]));
    profile.availabilityRevision = 1;
    const ids = [];
    for (const date of matchingDays(weekdays, 1, 2)) {
      for (let minute = startMinute; minute < endMinute; minute += slotMinutes) {
        ids.push(putSlot(member, date, minute));
      }
    }
    starts.set(member.key, ids);
  }

  const rafael = members.get('rafael-mendoza');
  const [pastDay] = matchingDays(rafael.weekdays, -1, 1);
  const bookings = [
    ['ana-villanueva', 'mara-santos', 'pending', starts.get('mara-santos')[0], 'Review my database schema.'],
    ['ben-ramos', 'mara-santos', 'confirmed', starts.get('mara-santos')[1], 'Discuss my algorithm assignment.'],
    ['carla-mendoza', rafael.key, 'completed', putSlot(rafael, pastDay, rafael.startMinute), 'Review adjusting entries.'],
    ['diego-reyes', rafael.key, 'canceled', putSlot(rafael, pastDay, rafael.startMinute + slotMinutes), 'Discuss the business plan outline.'],
    ['sofia-garcia', 'elena-cruz', 'pending', starts.get('elena-cruz')[0], 'Get feedback on my communication presentation.'],
  ];
  for (const [studentKey, instructorKey, status, slotId, topic] of bookings) {
    const student = members.get(studentKey);
    const instructor = members.get(instructorKey);
    const bookingId = `demo-${studentKey}`;
    const slot = docs.get(`slots/${slotId}`);
    const createdAt = new Date(Math.min(midnight, slot.start.getTime() - 5 * dayMs));
    const when = displayManilaTime(slot.start);
    docs.set(`bookings/${bookingId}`, {
      studentId: student.profileId, instructorId: instructor.profileId, slotId,
      status, topic, createdAt, statusBeforeCancel: 'confirmed',
    });
    Object.assign(slot, {
      isLocked: status !== 'canceled', inQueue: status === 'pending' || status === 'confirmed', bookingId,
    });
    const notify = (key, userId, message, at = createdAt) => docs.set(`notifications/${bookingId}-${key}`, {
      userId, bookingId, message, createdAt: at, read: false,
    });
    notify('request', instructor.profileId, `New request from ${student.name} for ${when}.`);
    notify('receipt', student.profileId, `Request sent to ${instructor.name} for ${when}. Waiting for approval.`);
    if (status !== 'pending') {
      notify('approval', student.profileId, `${instructor.name} approved your consultation on ${when}.`, new Date(createdAt.getTime() + 60_000));
    }
    if (status === 'completed') {
      docs.set(`sessionNotes/${bookingId}`, { text: 'Reviewed adjusting entries and agreed to practice accrual and deferral examples.' });
      notify('complete', student.profileId, `Your consultation with ${instructor.name} is marked completed.`, slot.end);
    }
    if (status === 'canceled') {
      const at = new Date(slot.start.getTime() - 3 * dayMs);
      notify('canceled', student.profileId, `${instructor.name} approved your cancellation for ${when}.`, at);
      notify('cancel-approval', instructor.profileId, `You approved ${student.name} cancellation for ${when}.`, at);
    }
  }
  return docs;
}
