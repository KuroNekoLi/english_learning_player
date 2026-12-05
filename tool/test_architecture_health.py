"""Smoke tests for the local architecture inventory algorithms."""
import unittest

from architecture_health import layer, module, normalize, resolve, scc


class ArchitectureHealthTest(unittest.TestCase):
    def test_strongly_connected_components(self):
        graph = {'a': {'b'}, 'b': {'a', 'c'}, 'c': {'d'},
                 'd': {'c'}, 'leaf': set(), 'self': {'self'}}
        self.assertEqual(scc(graph), [['a', 'b'], ['c', 'd'], ['self']])

    def test_import_resolution(self):
        f = 'lib/features/player/player_view_model.dart'
        self.assertEqual(resolve(f, '../sync/a.dart'), 'lib/features/sync/a.dart')
        self.assertEqual(resolve(f, 'package:english_learning_player/core/a.dart'),
                         'lib/core/a.dart')
        self.assertIsNone(resolve(f, 'package:flutter/material.dart'))
        self.assertIsNone(resolve(f, 'dart:async'))

    def test_layer_and_module_labels(self):
        self.assertEqual(layer('lib/features/progress/domain/a.dart'), 'domain')
        self.assertEqual(layer('lib/features/player/player_view_model.dart'), 'view_model')
        self.assertEqual(layer('lib/features/player/widgets/a.dart'), 'view')
        self.assertEqual(module('lib/core/audio/audio_engine.dart'), 'core/audio')

    def test_clone_normalization(self):
        self.assertEqual(normalize(['if','(', 'alpha', ')','return','123',';']),
                         normalize(['if','(', 'beta', ')','return','42',';']))
        self.assertNotEqual(normalize(['if','(', 'a', ')']),
                            normalize(['while','(', 'b', ')']))


if __name__ == '__main__':
    unittest.main()
