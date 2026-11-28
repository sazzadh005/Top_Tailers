import 'package:flutter_test/flutter_test.dart';
import 'package:top_tailers_/core/csv_export.dart';
import 'package:top_tailers_/data/supabase/json_mappers.dart';
import 'package:top_tailers_/models/support.dart';

void main() {
  complaintTests();
  csvTests();
  test('customer JSON carries the suspension state', () {
    final u = userFromJson({
      'id': 'a', 'name': 'N', 'email': 'e@x.com', 'role': 'customer', 'createdAt': '2026-11-01T00:00:00Z',
      'suspended': true, 'suspendedReason': 'abuse',
    });
    expect(u.suspended, isTrue);
    expect(u.suspendedReason, 'abuse');
    expect(u.copyWith(suspended: false).suspendedReason, isNull);
    expect(userFromJson({'id': 'a', 'name': 'N', 'email': 'e@x.com', 'role': 'customer', 'createdAt': '2026-11-01T00:00:00Z'}).suspended, isFalse);
  });

  test('deleted manager exposes remarks and restore state', () {
    final base = {
      'id': 'd', 'originalUserId': 'u', 'name': 'M', 'email': 'm@x.com', 'permissions': <String>[],
      'wasBlocked': false, 'accountCreatedAt': '2026-10-01T00:00:00Z', 'deletedAt': '2026-11-01T00:00:00Z',
    };
    final open = DeletedManager.fromJson({...base, 'remarks': 'Resigned'});
    expect(open.remarks, 'Resigned');
    expect(open.canRestore, isTrue);
    expect(DeletedManager.fromJson({...base, 'restoredAt': '2026-11-02T00:00:00Z'}).canRestore, isFalse);
  });
}

// Complaint JSON: creator vs customer and the assigned officer.
void complaintTests() {
  test('complaint carries officer, closure and creator (staff view)', () {
    final c = Complaint.fromJson({
      'id': 'c', 'ticketNo': 'T', 'subject': 'S', 'description': 'D', 'category': 'A', 'subcategory': 'B',
      'incidentAt': '2026-11-01T00:00:00Z', 'status': 'closed', 'createdAt': '2026-11-02T00:00:00Z', 'updatedAt': '2026-11-02T00:00:00Z',
      'closedAt': '2026-11-03T00:00:00Z', 'assignedOfficerName': 'Agent', 'createdByName': 'Agent', 'createdByRole': 'manager',
      'customerName': 'Rahim',
    });
    expect(c.assignedOfficerName, 'Agent');
    expect(c.closedAt, isNotNull);
    expect(c.createdByRole, 'manager');
    expect(c.customerName, 'Rahim');
  });
}

void csvTests() {
  test('csv: quoting, formulas and parsing round-trip', () {
    final csv = buildCsv(['a', 'b'], [['x,y', '=SUM(A1)'], ['he said "hi"', 'line\nbreak'], ['-5', '+88017']]);
    final back = parseCsv(csv);
    expect(back[1], ['x,y', "'=SUM(A1)"]);   // formula neutralised
    expect(back[2], ['he said "hi"', 'line\nbreak']);
    expect(back[3][0], '-5');                  // plain numbers stay numbers
    expect(parseCsv('code,price\r\nA-1,5\r\n\r\nB-2,6'), [['code', 'price'], ['A-1', '5'], ['B-2', '6']]);
    expect(() => csvRecords(parseCsv('x,y\n1,2'), ['code']), throwsFormatException);
    expect(csvRecords(parseCsv('Code, Price\nA-1, 5'), ['code']).single, {'code': 'A-1', 'price': '5'});
  });
}
