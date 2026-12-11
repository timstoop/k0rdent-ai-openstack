s/eyJ[A-Za-z0-9._-]{10,}/<masked-jwt>/g
s/([Bb]earer )[^ "']+/\1<masked>/g
s/([Xx]-[Aa]uth-[Tt]oken|[Xx]-[Ss]ubject-[Tt]oken|[Aa]ccess[Tt]oken|[Tt]oken|[Pp]assword|[Ss]ecret)("?[:=] *"?)[^ ",]{8,}/\1\2<masked>/g
/PRIVATE KEY/d
