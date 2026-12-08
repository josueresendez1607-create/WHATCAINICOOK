import 'package:sqflite/sqflite.dart';
import 'package:whatcanicook/database/database_helper.dart';
import 'package:whatcanicook/models/cooking_session.dart';

class CookingSessionRepository {
  CookingSessionRepository({DatabaseHelper? db})
    : _db = db ?? DatabaseHelper.instance;

  final DatabaseHelper _db;

  Future<CookingSession?> get(String recipeId) async {
    final db = await _db.database;
    final rows = await db.query(
      'cooking_sessions',
      where: 'recipe_id = ?',
      whereArgs: [recipeId],
      limit: 1,
    );
    if (rows.isEmpty) return null;
    return CookingSession.fromMap(rows.first);
  }

  Future<void> save(CookingSession session) async {
    final db = await _db.database;
    await db.insert(
      'cooking_sessions',
      session.toMap(),
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
  }

  Future<void> delete(String recipeId) async {
    final db = await _db.database;
    await db.delete(
      'cooking_sessions',
      where: 'recipe_id = ?',
      whereArgs: [recipeId],
    );
  }
}
