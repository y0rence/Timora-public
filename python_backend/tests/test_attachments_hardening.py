"""Вложения ИИ-чата (21.10.2026): картинка определяется по содержимому, а не по заявленному типу;
.docx с огромным распакованным размером («zip-бомба») не разбирается."""
import base64
import io
from pathlib import Path
import sys
import unittest
import zipfile
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

import attachments


def b64(raw: bytes) -> str:
    return base64.b64encode(raw).decode()


class AttachmentHardeningTests(unittest.TestCase):
    def test_tiff_named_as_image_never_reaches_pillow(self):
        tiff = b"II*\x00" + b"\x00" * 64            # заголовок TIFF, клиент называет его image/png
        with patch.object(attachments, "_ocr_text", side_effect=AssertionError("Pillow не должен открывать TIFF")):
            self.assertIsNone(attachments.extract({"name": "x.png", "mime": "image/png", "data": b64(tiff)}))

    def test_docx_zip_bomb_is_rejected_before_parsing(self):
        out = io.BytesIO()
        with zipfile.ZipFile(out, "w", zipfile.ZIP_DEFLATED) as archive:
            archive.writestr("word/document.xml", b"0" * (attachments.MAX_DOCX_UNPACKED + 1))
        raw = out.getvalue()
        self.assertLess(len(raw), attachments.MAX_BYTES)     # сжатый файл маленький
        self.assertEqual(attachments._docx_text(raw), "")

    def test_real_png_still_goes_to_ocr(self):
        png = b"\x89PNG\r\n\x1a\n" + b"\x00" * 32
        with patch.object(attachments, "_ocr_text", return_value="текст") as ocr:
            result = attachments.extract({"name": "a.png", "mime": "image/png", "data": b64(png)})
        ocr.assert_called_once()
        self.assertEqual(result["type"], "image")


if __name__ == "__main__":
    unittest.main()


class DocumentTextTests(unittest.TestCase):
    def test_docx_table_cells_are_extracted_in_order(self):
        import zipfile

        document = """<w:document xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main">
         <w:body><w:p><w:r><w:t>Введение</w:t></w:r></w:p><w:tbl><w:tr><w:tc>
         <w:p><w:r><w:t>Ускорение</w:t></w:r><w:r><w:t> — производная скорости</w:t></w:r></w:p>
         </w:tc></w:tr></w:tbl><w:p><w:r><w:t>Итоги</w:t></w:r></w:p></w:body></w:document>"""
        buffer = io.BytesIO()
        with zipfile.ZipFile(buffer, "w") as archive:
            archive.writestr("word/document.xml", document)
        self.assertEqual(attachments._docx_text(buffer.getvalue()), "Введение\nУскорение — производная скорости\nИтоги")


    def test_busy_pdf_is_optional_for_existing_callers(self):
        pdf = {"name": "sample.pdf", "data": b64(b"%PDF-1.7")}
        with patch.object(attachments, "_pdf_text", side_effect=attachments.PdfBusy):
            self.assertIsNone(attachments.extract(pdf))
            with self.assertRaises(attachments.PdfBusy):
                attachments.extract(pdf, raise_pdf_busy=True)
