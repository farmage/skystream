import 'package:flutter_riverpod/flutter_riverpod.dart';

/// An explicit request to edit search, from Home or the TV sidebar.
final searchEntryProvider = NotifierProvider<SearchEntry, int>(SearchEntry.new);

class SearchEntry extends Notifier<int> {
  @override
  int build() => 0;

  void open() => state++;
}
