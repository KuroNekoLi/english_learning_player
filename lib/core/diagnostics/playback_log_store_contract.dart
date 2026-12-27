abstract interface class PlaybackLogStore {
  Future<String> read();
  Future<void> write(String content);
}
