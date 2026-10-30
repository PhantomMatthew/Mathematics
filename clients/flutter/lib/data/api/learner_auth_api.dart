import '../../core/models/auth.dart';

abstract interface class LearnerAuthApi {
  Future<Map<String, dynamic>> previewLearnerHandoff(String code);
  Future<TokenPair> learnerLogin(Map<String, dynamic> credentials);
}
