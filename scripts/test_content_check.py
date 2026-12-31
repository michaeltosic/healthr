import unittest
from pathlib import Path
from check_content import findings, reviewed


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

    def test_only_the_project_address_is_an_allowed_web_address(self):
        # The ask: the public repository's address is the contact sent to Open Food Facts.
        address = "https:" + "//github.com/michaeltosic/healthr"
        for allowed in (address, address + ".git", "(" + address + ")."):
            self.assertEqual(findings(allowed), [], allowed)
        for other in (address + "-private", address + "/issues", address + ".example", address + "?token=1"):
            self.assertIn("web address", findings(other), other)

    def test_invented_demo_text_is_allowed(self):
        self.assertEqual(findings('A sample garden has 12 plants.'), [])

    def test_only_the_reviewed_bytes_of_the_sample_photo_pass(self):
        # The reader reads a bundled open sample photo; no other binary may slip in with it.
        path = Path("healthr/SampleMeal.jpg")
        data = (Path(__file__).parent.parent / path).read_bytes()
        self.assertTrue(reviewed(path, data))
        self.assertFalse(reviewed(path, data + b"changed"))
        self.assertFalse(reviewed(Path("healthr/Other.jpg"), data))


if __name__ == "__main__":
    unittest.main()
