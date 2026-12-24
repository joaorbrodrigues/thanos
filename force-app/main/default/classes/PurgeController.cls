/**
 * @description Ponte entre a tela purgeManager e PurgeService.
 **/
public with sharing class PurgeController {
    private static final Integer SAMPLE_SIZE = 10;
    private static final Integer RUNS_PER_PAGE = 10;
    // Limite da plataforma para OFFSET em SOQL.
    private static final Integer MAX_OFFSET = 2000;

    // Filhos genéricos (relacionáveis a qualquer objeto) que importam para quem aprova a exclusão.
    private static final Map<String, String> GENERIC_CHILDREN = new Map<String, String>{
        'ContentDocumentLink' => 'Vínculos de arquivos',
        'Attachment' => 'Anexos',
        'Note' => 'Notas',
        'Task' => 'Tarefas',
        'Event' => 'Eventos'
    };

    public class Option {
        @AuraEnabled
        public String label;
        @AuraEnabled
        public String value;

        public Option(String label, String value) {
            this.label = label;
            this.value = value;
        }
    }

    public class ObjectInfo {
        @AuraEnabled
        public String label;
        @AuraEnabled
        public String value;
        @AuraEnabled
        public Integer minRetentionDays;
        @AuraEnabled
        public List<String> cascadeChildren = new List<String>();
    }

    public class FieldInfo {
        @AuraEnabled
        public String label;
        @AuraEnabled
        public String value;
        @AuraEnabled
        public String kind;
        @AuraEnabled
        public List<Option> options = new List<Option>();
    }

    public class Context {
        @AuraEnabled
        public Boolean canOperate;
        @AuraEnabled
        public Boolean canApprove;
        @AuraEnabled
        public List<ObjectInfo> objects = new List<ObjectInfo>();
        @AuraEnabled
        public Datetime nextScheduledRun;
        @AuraEnabled
        public List<Option> runStatuses = new List<Option>();
        @AuraEnabled
        public List<String> configurationErrors = new List<String>();
    }

    public class RunPage {
        @AuraEnabled
        public List<PurgeRun__c> runs;
        @AuraEnabled
        public Integer pageNumber;
        @AuraEnabled
        public Integer pageSize;
        @AuraEnabled
        public Integer totalPages;
        @AuraEnabled
        public Integer totalRuns;
        @AuraEnabled
        public Integer pendingApprovals;
        @AuraEnabled
        public List<String> objects = new List<String>();
    }

    public class Approver {
        @AuraEnabled
        public Id id;
        @AuraEnabled
        public String name;
        @AuraEnabled
        public String email;
        @AuraEnabled
        public String profile;
    }

    public class ScheduledPolicy {
        @AuraEnabled
        public Id id;
        @AuraEnabled
        public String name;
        @AuraEnabled
        public String objectLabel;
        @AuraEnabled
        public Integer retentionDays;
        @AuraEnabled
        public String filters;
        @AuraEnabled
        public String problem;
        @AuraEnabled
        public String scheduledBy;
        @AuraEnabled
        public Id lastRunId;
        @AuraEnabled
        public Datetime lastRunDate;
        @AuraEnabled
        public String lastRunStatus;
        @AuraEnabled
        public String lastRunStatusLabel;
        @AuraEnabled
        public String lastRunErrors;
        @AuraEnabled
        public Decimal lastRunDeleted;
    }

    public class ScheduleOverview {
        @AuraEnabled
        public Integer dailyHour;
        @AuraEnabled
        public String timeZone;
        @AuraEnabled
        public Datetime nextRun;
        @AuraEnabled
        public List<ScheduledPolicy> policies = new List<ScheduledPolicy>();
    }

    public class SampleRow {
        @AuraEnabled
        public String id;
        @AuraEnabled
        public String name;
        @AuraEnabled
        public Datetime createdDate;
        @AuraEnabled
        public String createdBy;
        @AuraEnabled
        public String lastModifiedBy;
        @AuraEnabled
        public Datetime systemModstamp;
    }

    @AuraEnabled
    public static Context getContext() {
        try {
            Context result = new Context();
            result.canOperate = PurgeService.hasPermission(PurgeService.OPERATOR_PERMISSION);
            result.canApprove = PurgeService.hasPermission(PurgeService.APPROVER_PERMISSION);
            if (!result.canOperate) {
                return result;
            }
            result.nextScheduledRun = PurgeService.getNextScheduledRun();
            for (Schema.PicklistEntry entry : PurgeRun__c.Status__c.getDescribe().getPicklistValues()) {
                result.runStatuses.add(new Option(entry.getLabel(), entry.getValue()));
            }
            if (PurgeService.getDailyHour() == null) {
                result.configurationErrors.add('Configuração de Expurgo: informe uma hora entre 0 e 23.');
            }
            if (PurgeService.getApprovalWindowHours() == null) {
                result.configurationErrors.add(
                    'Configuração de Expurgo: informe um prazo de aprovação entre 1 e 168 horas.'
                );
            }
            for (PurgeAllowedObject__mdt item : PurgeService.getAllowedObjects()) {
                // Um cadastro incorreto não pode impedir o uso dos demais objetos.
                Schema.DescribeSObjectResult describe;
                try {
                    describe = PurgeService.describeAllowed(item.ObjectApiName__c);
                } catch (PurgeException e) {
                    result.configurationErrors.add(e.getMessage());
                    continue;
                }
                ObjectInfo info = new ObjectInfo();
                info.label = describe.getLabel();
                info.value = item.ObjectApiName__c;
                info.minRetentionDays = item.MinRetentionDays__c?.intValue();
                info.cascadeChildren = getCascadeChildren(describe);
                result.objects.add(info);
            }
            return result;
        } catch (Exception e) {
            throw toAuraException(e);
        }
    }

    @AuraEnabled
    public static List<FieldInfo> getFields(String objectApiName) {
        try {
            PurgeService.requirePermission(PurgeService.OPERATOR_PERMISSION);
            List<FieldInfo> result = new List<FieldInfo>();
            for (Schema.SObjectField token : PurgeService.describeAllowed(objectApiName).fields.getMap().values()) {
                Schema.DescribeFieldResult field = token.getDescribe();
                if (!PurgeQueryBuilder.isSupported(field)) {
                    continue;
                }
                FieldInfo info = new FieldInfo();
                info.label = field.getLabel() + ' (' + field.getName() + ')';
                info.value = field.getName();
                info.kind = PurgeQueryBuilder.getKind(field);
                if (info.kind == 'picklist') {
                    for (Schema.PicklistEntry entry : field.getPicklistValues()) {
                        info.options.add(new Option(entry.getLabel(), entry.getValue()));
                    }
                }
                result.add(info);
            }
            return result;
        } catch (Exception e) {
            throw toAuraException(e);
        }
    }

    @AuraEnabled
    public static List<PurgePolicy__c> getPolicies() {
        try {
            PurgeService.requirePermission(PurgeService.OPERATOR_PERMISSION);
            return [
                SELECT
                    Id,
                    Name,
                    ObjectApiName__c,
                    RetentionDays__c,
                    BatchSize__c,
                    FiltersJson__c,
                    IsScheduled__c,
                    ScheduledBy__r.Name
                FROM PurgePolicy__c
                WITH SYSTEM_MODE
                ORDER BY Name
                LIMIT 200
            ];
        } catch (Exception e) {
            throw toAuraException(e);
        }
    }

    @AuraEnabled
    public static Id savePolicy(
        Id policyId,
        String name,
        String objectApiName,
        Integer retentionDays,
        Integer batchSize,
        String filtersJson
    ) {
        try {
            return PurgeService.savePolicy(
                new PurgePolicy__c(
                    Id = policyId,
                    Name = name,
                    ObjectApiName__c = objectApiName,
                    RetentionDays__c = retentionDays,
                    BatchSize__c = batchSize,
                    FiltersJson__c = filtersJson
                )
            );
        } catch (Exception e) {
            throw toAuraException(e);
        }
    }

    @AuraEnabled
    public static List<Approver> getApprovers() {
        try {
            List<Approver> result = new List<Approver>();
            for (User approverUser : PurgeService.getApprovers()) {
                Approver item = new Approver();
                item.id = approverUser.Id;
                item.name = approverUser.Name;
                item.email = approverUser.Email;
                item.profile = approverUser.Profile?.Name;
                result.add(item);
            }
            return result;
        } catch (Exception e) {
            throw toAuraException(e);
        }
    }

    @AuraEnabled
    public static ScheduleOverview getScheduleOverview() {
        try {
            PurgeService.requirePermission(PurgeService.OPERATOR_PERMISSION);
            ScheduleOverview result = new ScheduleOverview();
            result.dailyHour = PurgeService.getDailyHour();
            result.timeZone = PurgeService.getTimeZone();
            result.nextRun = PurgeService.getNextScheduledRun();
            for (PurgePolicy__c policy : [
                SELECT
                    Id,
                    Name,
                    ObjectApiName__c,
                    RetentionDays__c,
                    FiltersJson__c,
                    ScheduledBy__r.Name,
                    (
                        SELECT Id, CreatedDate, Status__c, toLabel(Status__c) statusLabel, DeletedCount__c, ErrorSummary__c
                        FROM PurgeRuns__r
                        WHERE IsScheduled__c = TRUE
                        ORDER BY CreatedDate DESC
                        LIMIT 1
                    )
                FROM PurgePolicy__c
                WHERE IsScheduled__c = TRUE
                WITH SYSTEM_MODE
                ORDER BY ObjectApiName__c, Name
                LIMIT 200
            ]) {
                result.policies.add(toScheduledPolicy(policy));
            }
            return result;
        } catch (Exception e) {
            throw toAuraException(e);
        }
    }

    @AuraEnabled
    public static void setSchedule(Id policyId, Boolean isEnabled) {
        try {
            PurgeService.setSchedule(policyId, isEnabled);
        } catch (Exception e) {
            throw toAuraException(e);
        }
    }

    @AuraEnabled
    public static Id startDryRun(Id policyId) {
        try {
            return PurgeService.startDryRun(policyId);
        } catch (Exception e) {
            throw toAuraException(e);
        }
    }

    @AuraEnabled
    public static void approveRun(Id runId) {
        try {
            PurgeService.approve(runId);
        } catch (Exception e) {
            throw toAuraException(e);
        }
    }

    @AuraEnabled
    public static void cancelRun(Id runId) {
        try {
            PurgeService.cancel(runId);
        } catch (Exception e) {
            throw toAuraException(e);
        }
    }

    /**
     * @description Página de execuções, da mais recente para a mais antiga. Filtro nulo não restringe.
     **/
    @AuraEnabled
    public static RunPage getRuns(Integer pageNumber, String status, String objectApiName, Boolean isScheduled) {
        try {
            PurgeService.requirePermission(PurgeService.OPERATOR_PERMISSION);
            PurgeService.syncInterruptedRuns();
            PurgeService.expireOldSimulations();

            RunPage result = new RunPage();
            result.pageSize = RUNS_PER_PAGE;
            result.pendingApprovals = PurgeService.countPendingApprovals();
            for (AggregateResult row : [
                SELECT ObjectApiName__c objectApiName
                FROM PurgeRun__c
                WHERE ObjectApiName__c != NULL
                WITH SYSTEM_MODE
                GROUP BY ObjectApiName__c
                ORDER BY ObjectApiName__c
            ]) {
                result.objects.add((String) row.get('objectApiName'));
            }

            List<String> conditions = new List<String>();
            if (String.isNotBlank(status)) {
                conditions.add('Status__c = :status');
            }
            if (String.isNotBlank(objectApiName)) {
                conditions.add('ObjectApiName__c = :objectApiName');
            }
            if (isScheduled != null) {
                conditions.add('IsScheduled__c = :isScheduled');
            }
            String whereClause = conditions.isEmpty() ? '' : ' WHERE ' + String.join(conditions, ' AND ');
            Map<String, Object> binds = new Map<String, Object>{
                'status' => status,
                'objectApiName' => objectApiName,
                'isScheduled' => isScheduled
            };

            result.totalRuns = Database.countQueryWithBinds(
                'SELECT COUNT() FROM PurgeRun__c' + whereClause,
                binds,
                AccessLevel.SYSTEM_MODE
            );
            Integer pages = (result.totalRuns + RUNS_PER_PAGE - 1) / RUNS_PER_PAGE;
            result.totalPages = Math.max(1, Math.min(pages, MAX_OFFSET / RUNS_PER_PAGE + 1));
            result.pageNumber = Math.max(1, Math.min(pageNumber ?? 1, result.totalPages));
            Integer firstRow = (result.pageNumber - 1) * RUNS_PER_PAGE;
            result.runs = Database.queryWithBinds(
                'SELECT Id, Name, Policy__r.Name, ObjectApiName__c, Query__c, Status__c, ' +
                    'toLabel(Status__c) statusLabel, MatchedCount__c, DeletedCount__c, FailedCount__c, ' +
                    'ErrorSummary__c, IsScheduled__c, CreatedDate, CreatedBy.Name, ApprovedBy__r.Name ' +
                    'FROM PurgeRun__c' +
                    whereClause +
                    ' ORDER BY CreatedDate DESC, Id DESC LIMIT ' +
                    RUNS_PER_PAGE +
                    ' OFFSET ' +
                    firstRow,
                binds,
                AccessLevel.SYSTEM_MODE
            );
            return result;
        } catch (Exception e) {
            throw toAuraException(e);
        }
    }

    @AuraEnabled
    public static List<SampleRow> getSample(Id runId) {
        try {
            PurgeService.requirePermission(PurgeService.OPERATOR_PERMISSION);
            PurgeRun__c run = [
                SELECT ObjectApiName__c, Query__c
                FROM PurgeRun__c
                WHERE Id = :runId
                WITH SYSTEM_MODE
            ];
            Schema.DescribeSObjectResult describe = PurgeService.describeAllowed(run.ObjectApiName__c);
            String nameField = getNameField(describe);

            // Nem todo objeto padrão tem os campos de auditoria.
            Map<String, Schema.SObjectField> fields = describe.fields.getMap();
            Boolean hasCreatedBy = fields.containsKey('CreatedById');
            Boolean hasLastModifiedBy = fields.containsKey('LastModifiedById');
            Boolean hasSystemModstamp = fields.containsKey('SystemModstamp');

            List<String> columns = new List<String>{ 'Id', 'CreatedDate' };
            if (nameField != null) {
                columns.add(nameField);
            }
            if (hasCreatedBy) {
                columns.add('CreatedBy.Name');
            }
            if (hasLastModifiedBy) {
                columns.add('LastModifiedBy.Name');
            }
            if (hasSystemModstamp) {
                columns.add('SystemModstamp');
            }
            String query =
                'SELECT ' +
                String.join(columns, ', ') +
                run.Query__c.removeStart('SELECT Id') +
                ' LIMIT ' +
                SAMPLE_SIZE;

            List<SampleRow> result = new List<SampleRow>();
            for (SObject record : Database.query(query, AccessLevel.SYSTEM_MODE)) {
                SampleRow row = new SampleRow();
                row.id = record.Id;
                row.name = String.valueOf(record.get(nameField == null ? 'Id' : nameField));
                row.createdDate = (Datetime) record.get('CreatedDate');
                row.createdBy = hasCreatedBy ? (String) record.getSObject('CreatedBy')?.get('Name') : null;
                row.lastModifiedBy = hasLastModifiedBy
                    ? (String) record.getSObject('LastModifiedBy')?.get('Name')
                    : null;
                row.systemModstamp = hasSystemModstamp ? (Datetime) record.get('SystemModstamp') : null;
                result.add(row);
            }
            return result;
        } catch (Exception e) {
            throw toAuraException(e);
        }
    }

    private static ScheduledPolicy toScheduledPolicy(PurgePolicy__c policy) {
        ScheduledPolicy item = new ScheduledPolicy();
        item.id = policy.Id;
        item.name = policy.Name;
        item.objectLabel = policy.ObjectApiName__c;
        item.retentionDays = policy.RetentionDays__c?.intValue();
        item.scheduledBy = policy.ScheduledBy__r?.Name;

        Map<String, Schema.SObjectField> fields = new Map<String, Schema.SObjectField>();
        try {
            Schema.DescribeSObjectResult describe = PurgeService.describeAllowed(policy.ObjectApiName__c);
            item.objectLabel = describe.getLabel();
            fields = describe.fields.getMap();
        } catch (PurgeException e) {
            item.problem = e.getMessage();
        }
        item.filters = PurgeQueryBuilder.summarize(fields, PurgeQueryBuilder.parse(policy.FiltersJson__c));

        for (PurgeRun__c run : policy.PurgeRuns__r) {
            item.lastRunId = run.Id;
            item.lastRunDate = run.CreatedDate;
            item.lastRunStatus = run.Status__c;
            item.lastRunStatusLabel = (String) run.get('statusLabel');
            item.lastRunErrors = run.ErrorSummary__c;
            item.lastRunDeleted = run.DeletedCount__c;
        }
        return item;
    }

    private static String getNameField(Schema.DescribeSObjectResult describe) {
        for (Schema.SObjectField token : describe.fields.getMap().values()) {
            if (token.getDescribe().isNameField()) {
                return token.getDescribe().getName();
            }
        }
        return null;
    }

    private static List<String> getCascadeChildren(Schema.DescribeSObjectResult describe) {
        Set<String> labels = new Set<String>();
        for (Schema.ChildRelationship relation : describe.getChildRelationships()) {
            String child = String.valueOf(relation.getChildSObject());
            Boolean isSystemChild = child.endsWith('Share') || child.endsWith('History') || child.endsWith('Feed');
            if (!relation.isCascadeDelete() || isSystemChild) {
                continue;
            }
            if (GENERIC_CHILDREN.containsKey(child)) {
                labels.add(GENERIC_CHILDREN.get(child));
            } else if (relation.getField().getDescribe().getReferenceTo().size() == 1) {
                // Relacionamento polimórfico é infraestrutura da plataforma; o específico é filho de negócio.
                labels.add(relation.getChildSObject().getDescribe().getLabel());
            }
        }
        return new List<String>(labels);
    }

    private static AuraHandledException toAuraException(Exception e) {
        AuraHandledException result = new AuraHandledException(e.getMessage());
        result.setMessage(e.getMessage());
        return result;
    }
}
