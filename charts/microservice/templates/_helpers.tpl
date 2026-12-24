{{/* ime servisa: ime release-a, osim ako je postavljen nameOverride */}}
{{- define "microservice.name" -}}
{{- default .Release.Name .Values.nameOverride | trunc 63 | trimSuffix "-" -}}
{{- end -}}

{{/* pod labels, ono sto identifikuje podove , i koje cemo koristiti u matchLables tako da moraju da budu uinque a ne hardcoded */}}
{{- define "microservice.selectorLabels" -}}
app.kubernetes.io/name: {{ include "microservice.name" . }}
app.kubernetes.io/instance: {{ .Release.Name }}
{{- end -}}

{{/* Verzija u labelama: image tag, ili appVersion iz Chart.yaml. */}}
{{- define "microservice.version" -}}
{{- .Values.image.tag | default .Chart.AppVersion | trunc 63 | trimSuffix "-" -}}
{{- end -}}

{{/* Sve labele: selector labele + verzija i vlasništvo. */}}
{{- define "microservice.labels" -}}
{{ include "microservice.selectorLabels" . }}
app.kubernetes.io/version: {{ include "microservice.version" . | quote }}
app.kubernetes.io/part-of: uber-lite
app.kubernetes.io/managed-by: {{ .Release.Service }}
helm.sh/chart: {{ printf "%s-%s" .Chart.Name .Chart.Version | replace "+" "_" | trunc 63 | trimSuffix "-" }}
{{- end -}}


{{/* repo:tag@digest (qa, prod), repo@digest, or repo:tag (dev). With a digest the node pulls by the digest; the tag is there
     for people. Fails without a repository. */}}
{{- define "microservice.image" -}}
{{- $repo := required "image.repository is required" .Values.image.repository -}}
{{- if .Values.image.digest -}}
{{ $repo }}{{ with .Values.image.tag }}:{{ . }}{{ end }}@{{ .Values.image.digest }}
{{- else -}}
{{ $repo }}:{{ .Values.image.tag | default .Chart.AppVersion }}
{{- end -}}
{{- end -}}

{{/* Jedan NetworkPolicy peer iz unosa u values-u: ipBlock, ili namespace i/ili pod selektor (jedan element = AND). */}}
{{- define "microservice.peer" -}}
{{- if .cidr }}
ipBlock:
  cidr: {{ .cidr }}
{{- else }}
{{- with .namespace }}
namespaceSelector:
  matchLabels:
    kubernetes.io/metadata.name: {{ . }}
{{- end }}
{{- if or .podName .podLabels }}
podSelector:
  matchLabels:
    {{- with .podName }}
    app.kubernetes.io/name: {{ . }}
    {{- end }}
    {{- with .podLabels }}
    {{- toYaml . | nindent 4 }}
    {{- end }}
{{- end }}
{{- end }}
{{- end -}}

{{/* Ime migracije: ime Job-a, NetworkPolicy-ja i labela pod-a migracije. */}}
{{- define "microservice.migrationName" -}}
{{- printf "%s-migrate" (include "microservice.name" .) | trunc 63 | trimSuffix "-" -}}
{{- end -}}

{{/* The Gateway listeners a route attaches to: always the internal one, plus the public one when the route has
     public hostnames. The Gateway itself belongs to the platform. */}}
{{- define "microservice.parentRefs" -}}
{{- $gw := .Values.route.gateway -}}
- name: {{ required "route.gateway.name is required" $gw.name }}
  namespace: {{ required "route.gateway.namespace is required" $gw.namespace }}
  {{- with $gw.sectionName }}
  sectionName: {{ . }}
  {{- end }}
{{- if .Values.route.hostnames.public }}
- name: {{ $gw.name }}
  namespace: {{ $gw.namespace }}
  sectionName: {{ required "public hostnames need route.gateway.publicSectionName" $gw.publicSectionName }}
{{- end }}
{{- end -}}


{{/* One SLO selector, {metric, matchers}, with this service's job label added: metric{job="x", matchers}. */}}
{{- define "microservice.sloSelector" -}}
{{ required "every SLO selector needs a metric" .sel.metric }}{job="{{ .job }}"{{ with .sel.matchers }}, {{ . }}{{ end }}}
{{- end -}}


{{/*
  THIS generates the expression the prometheusrule.yaml template uses; it's long, so it lives here once.
  An SLO's error ratio over one window, from {sli, job, window} (19.5). Everything is summed by
     namespace, job and team, so the result keeps the labels Alertmanager routes on:
     - errors: errors / total,  with "or total * 0" so no errors at all reads 0 instead of no data.
     - good:   1 - good / total. */}}
{{- define "microservice.sloErrorRatio" -}}
{{- $sum := printf "sum by (namespace, job, team) (rate(%%s[%s]))" .window -}}
{{- $total := printf $sum (include "microservice.sloSelector" (dict "sel" (required "every SLO needs sli.total" .sli.total) "job" .job)) -}}
{{- if and .sli.errors (not .sli.good) -}}
({{ printf $sum (include "microservice.sloSelector" (dict "sel" .sli.errors "job" .job)) }}
  or {{ $total }} * 0)
/ {{ $total }}
{{- else if and .sli.good (not .sli.errors) -}}
1 - (
  {{ printf $sum (include "microservice.sloSelector" (dict "sel" .sli.good "job" .job)) }}
/ {{ $total }}
)
{{- else -}}
{{- fail "every SLO needs exactly one of sli.errors and sli.good" -}}
{{- end -}}
{{- end -}}
