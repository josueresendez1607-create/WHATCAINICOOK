import 'package:sqflite/sqflite.dart';
import 'package:whatcanicook/database/database_helper.dart';
import 'package:whatcanicook/models/user_profile.dart';

class ProfileRepository {
  ProfileRepository({DatabaseHelper? helper})
    : _helper = helper ?? DatabaseHelper.instance;

  final DatabaseHelper _helper;

  Future<UserProfile> load() async {
    final db = await _helper.database;
    final rows = await db.query('profile', where: 'id = 1', limit: 1);
    if (rows.isEmpty) return UserProfile.empty;
    return UserProfile.fromMap(rows.first);
  }

  Future<void> save(UserProfile profile) async {
    final db = await _helper.database;
    await db.update(
      'profile',
      profile.toMap(),
      where: 'id = 1',
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
  }


}
