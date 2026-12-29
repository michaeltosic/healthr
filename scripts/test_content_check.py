import unittest
from check_content import findings


class ContentCheckTests(unittest.TestCase):
    def test_publication_guard_rejects_private_material(self):
        # The approved app-frame plan requires a publication privacy check.
        examples = {
            "private key": "-----BEGIN " + "PRIVATE KEY-----",
            "access token": "ghp_" + "x" * 20,
            "email address": "reader" + "@" + "example.invalid",
            "IP address": "192" + ".0.2.1",
            "web address": "https:" + "//example.invalid/page",
            "postal address": "123 " + "Example Street",
            "name field": 'patient_' + 'name="Example"',
            "health record": 'patient_' + 'id="123"',
        }
        for expected, value in examples.items():
            with self.subTest(expected=expected):
                self.assertIn(expected, findings(value))

    def test_invented_demo_text_is_allowed(self):
        self.assertEqual(findings('A sample garden has 12 plants.'), [])


if __name__ == "__main__":
    unittest.main()
