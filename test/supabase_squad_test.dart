import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:runway/app/split_math.dart';
import 'package:runway/app/squad.dart';
import 'package:runway/app/supabase_squad.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

void main() {
  group('every Squad failure becomes a message for the person', () {
    Future<String> failsWith(Object error) async {
      try {
        // Throws whatever a reply might: exceptions, errors, anything.
        // ignore: only_throw_errors
        await SupabaseSquad.guard<void>(() async => throw error);
      } on SquadException catch (e) {
        return e.message;
      }
      fail('$error got through');
    }

    test('server rules are worded for people', () async {
      expect(
        await failsWith(const PostgrestException(message: 'squad_full')),
        contains('full'),
      );
      expect(
        await failsWith(const PostgrestException(message: 'something_new')),
        'Something went wrong with Squad. Try again.',
      );
    });

    test('no connection', () async {
      expect(
        await failsWith(Exception('SocketException: offline')),
        contains('Check your connection'),
      );
    });

    test('a request that hangs counts as no connection', () async {
      try {
        await SupabaseSquad.guard<void>(
          () => Completer<void>().future,
          timeout: const Duration(milliseconds: 10),
        );
        fail('the hung request never ended');
      } on SquadException catch (e) {
        expect(e.message, contains('Couldn\'t reach Squad'));
      }
    });

    test('a reply that isn\'t shaped as expected', () async {
      // A failed cast (`rows as List`) and `.single` on an empty reply.
      expect(await failsWith(TypeError()), isNotEmpty);
      expect(await failsWith(StateError('No element')), isNotEmpty);
    });

    test('its own messages pass through untouched', () async {
      expect(await failsWith(const SquadException('Nope')), 'Nope');
    });

    test('a result comes back as is', () async {
      expect(await SupabaseSquad.guard(() async => 42), 42);
    });
  });

  group('an odd squadmate profile doesn\'t break Squad', () {
    test('bad days, name and emoji get stand-ins', () {
      final m = SupabaseSquad.member({
        'user_id': 'u2',
        'profiles': <String, dynamic>{
          'first_name': null,
          'emoji': 7,
          'streak': '3',
          'no_delivery_days': [
            true,
            null,
            [true],
            'yes',
            false,
            true,
          ],
        },
      }, 'u1');
      expect(m.name, 'Someone');
      expect(m.emoji, '🙂');
      expect(m.streak, 0);
      expect(m.noDeliveryDays, [true, false, false, false, false, true]);
      expect(m.isMe, isFalse);
    });

    test('missing days and a blank name', () {
      final m = SupabaseSquad.member({
        'user_id': 'u1',
        'profiles': <String, dynamic>{
          'first_name': '  ',
          'emoji': '🦊',
          'streak': 2,
          'no_delivery_days': 'oops',
        },
      }, 'u1');
      expect(m.name, 'Someone');
      expect(m.emoji, '🦊');
      expect(m.streak, 2);
      expect(m.noDeliveryDays, isEmpty);
      expect(m.isMe, isTrue);
    });

    test('a good profile reads as is', () {
      final m = SupabaseSquad.member({
        'user_id': 'u2',
        'profiles': <String, dynamic>{
          'first_name': 'Priya',
          'emoji': '🐼',
          'streak': 5,
          'no_delivery_days': [true, false],
        },
      }, 'u1');
      expect(m.name, 'Priya');
      expect(m.emoji, '🐼');
      expect(m.noDeliveryDays, [true, false]);
    });
  });

  test('live and deleted splits come back together, newest first', () {
    SharedExpense split(String id, int day, {bool deleted = false}) =>
        SharedExpense(
          id: id,
          paidBy: 'u1',
          description: id,
          totalCents: 100,
          shares: const {'u1': 50, 'u2': 50},
          createdAt: DateTime.utc(2026, 11, day),
          deleted: deleted,
        );
    final merged = SupabaseSquad.mergeSplits(
      [split('a', 3), split('c', 1)],
      [split('b', 2, deleted: true)],
    );
    expect([for (final e in merged) e.id], ['a', 'b', 'c']);
    expect(merged[1].deleted, isTrue);
  });
}
