if (NOT DEFINED MLKEM_KEY_C)
    message(FATAL_ERROR "libressl-patch: MLKEM_KEY_C not set")
endif()

if (NOT EXISTS "${MLKEM_KEY_C}")
    message(FATAL_ERROR "libressl-patch: file not found: ${MLKEM_KEY_C}")
endif()

file(READ "${MLKEM_KEY_C}" LIBRESSL_PATCH_CONTENTS)

set(LIBRESSL_PATCH_NEEDLE_LF   "\tdefault:\n\t\treturn 0;\n\t}\n\treturn 0;\n}")
set(LIBRESSL_PATCH_REPLACE_LF  "\t}\n\treturn 0;\n}")
set(LIBRESSL_PATCH_NEEDLE_CRLF "\tdefault:\r\n\t\treturn 0;\r\n\t}\r\n\treturn 0;\r\n}")
set(LIBRESSL_PATCH_REPLACE_CRLF "\t}\r\n\treturn 0;\r\n}")

string(REPLACE "${LIBRESSL_PATCH_NEEDLE_LF}"   "${LIBRESSL_PATCH_REPLACE_LF}"
       LIBRESSL_PATCH_CONTENTS "${LIBRESSL_PATCH_CONTENTS}")
string(REPLACE "${LIBRESSL_PATCH_NEEDLE_CRLF}" "${LIBRESSL_PATCH_REPLACE_CRLF}"
       LIBRESSL_PATCH_CONTENTS "${LIBRESSL_PATCH_CONTENTS}")

string(FIND "${LIBRESSL_PATCH_CONTENTS}" "${LIBRESSL_PATCH_NEEDLE_LF}"   LIBRESSL_PATCH_LEFT_LF)
string(FIND "${LIBRESSL_PATCH_CONTENTS}" "${LIBRESSL_PATCH_NEEDLE_CRLF}" LIBRESSL_PATCH_LEFT_CRLF)

if (NOT LIBRESSL_PATCH_LEFT_LF EQUAL -1 OR NOT LIBRESSL_PATCH_LEFT_CRLF EQUAL -1)
    message(FATAL_ERROR "libressl-patch: unreachable-return pattern still present in ${MLKEM_KEY_C}")
endif()

file(WRITE "${MLKEM_KEY_C}" "${LIBRESSL_PATCH_CONTENTS}")
