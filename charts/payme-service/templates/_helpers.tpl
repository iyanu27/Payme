{{- define "payme.name" -}}
{{- .Release.Name | trunc 63 | trimSuffix "-" -}}
{{- end -}}

{{- define "payme.labels" -}}
app.kubernetes.io/name: {{ include "payme.name" . }}
app.kubernetes.io/part-of: payme
app.kubernetes.io/version: {{ .Values.image.tag | default .Chart.AppVersion | quote }}
app.kubernetes.io/managed-by: {{ .Release.Service }}
{{- end -}}

{{- define "payme.selector" -}}
app.kubernetes.io/name: {{ include "payme.name" . }}
{{- end -}}
