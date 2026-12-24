{{/*
  What goes after a component's name to make its Application's name. The cluster Argo CD itself runs on (home): nothing,
  so the list reads kong, monitoring, rider-api. Another cluster managed from the same Argo CD: -<env> (kong-qa), because
  two Applications in one namespace can't share a name.
*/}}
{{- define "root.suffix" -}}
{{- if not .Values.home }}-{{ .Values.env }}{{ end -}}
{{- end -}}
