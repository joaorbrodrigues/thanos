/**
 * @description Regras do expurgo: objetos permitidos, retenção mínima, simulação, aprovação e cancelamento.
 **/
public without sharing class PurgeService {
    public static final String STATUS_COUNTING = 'Counting';
    public static final String STATUS_AWAITING_APPROVAL = 'AwaitingApproval';
    public static final String STATUS_DELETING = 'Deleting';
    public static final String STATUS_COMPLETED = 'Completed';
    public static final String STATUS_COMPLETED_WITH_ERRORS = 'CompletedWithErrors';
    public static final String STATUS_FAILED = 'Failed';
    public static final String STATUS_CANCELLED = 'Cancelled';
    public static final String STATUS_EXPIRED = 'Expired';

    public static final String OPERATOR_PERMISSION = 'Purge_Operator';
    public static final String APPROVER_PERMISSION = 'Purge_Approver';

    @TestVisible
    private static final String JOB_NAME = 'Expurgo de Dados - execução diária';
    // O job acorda a cada hora e só trabalha no horário configurado em PurgeSetting__mdt,
    // para que a mudança de horário valha sem reagendar nada.
    private static final String JOB_CRON = '0 0 * * * ?';
    private static final Integer MAX_SCHEDULED_POLICIES = 25;
    private static final Integer MAX_APPROVAL_WINDOW_HOURS = 168;
    private static final Integer MAX_BATCH_SIZE = 2000;
    public static final Set<String> RUNNING = new Set<String>{ STATUS_COUNTING, STATUS_DELETING };
    public static final String ALREADY_RUNNING = 'Já existe uma execução em andamento para este objeto.';

    @TestVisible
    private static Set<String> permissionsForTest;
    @TestVisible
    private static Boolean sandboxForTest;
    @TestVisible
    private static Integer dailyHourForTest;
    @TestVisible
    private static Integer approvalWindowForTest;

    @TestVisible
    private static Map<String, PurgeAllowedObject__mdt> allowedObjects {
        get {
            if (allowedObjects == null) {
                allowedObjects = new Map<String, PurgeAllowedObject__mdt>();
                for (PurgeAllowedObject__mdt item : PurgeAllowedObject__mdt.getAll().values()) {
                    if (item.IsActive__c) {
                        allowedObjects.put(item.ObjectApiName__c, item);
                    }
                }
            }
            return allowedObjects;
        }
        set;
    }

    public static Boolean hasPermission(String permission) {
        return permissionsForTest != null
            ? permissionsForTest.contains(permission)
            : FeatureManagement.checkPermission(permission);
    }

    public static void requirePermission(String permission) {
        if (!hasPermission(permission)) {
            throw new PurgeException('Você não tem permissão para esta ação.');
        }
    }

    /**
     * @description Usuários ativos com a permissão de aprovador, seja por conjunto de permissões,
     *              grupo de conjuntos ou perfil.
     **/
    public static List<User> getApprovers() {
        requirePermission(OPERATOR_PERMISSION);
        Set<Id> permissionSetIds = new Set<Id>();
        for (SetupEntityAccess access : [
            SELECT ParentId
            FROM SetupEntityAccess
            WHERE
                SetupEntityId IN (SELECT Id FROM CustomPermission WHERE DeveloperName = :APPROVER_PERMISSION)
            WITH SYSTEM_MODE
        ]) {
            permissionSetIds.add(access.ParentId);
        }
        Set<Id> groupIds = new Set<Id>();
        for (PermissionSetGroupComponent component : [
            SELECT PermissionSetGroupId
            FROM PermissionSetGroupComponent
            WHERE PermissionSetId IN :permissionSetIds
            WITH SYSTEM_MODE
        ]) {
            groupIds.add(component.PermissionSetGroupId);
        }
        Set<Id> userIds = new Set<Id>();
        for (PermissionSetAssignment assignment : [
            SELECT AssigneeId
            FROM PermissionSetAssignment
            WHERE
                (PermissionSetId IN :permissionSetIds OR PermissionSetGroupId IN :groupIds)
                AND Assignee.IsActive = TRUE
                AND (ExpirationDate = NULL OR ExpirationDate > :Datetime.now())
            WITH SYSTEM_MODE
            LIMIT 2000
        ]) {
            userIds.add(assignment.AssigneeId);
        }
        return [
            SELECT Id, Name, Email, Profile.Name
            FROM User
            WHERE Id IN :userIds
            WITH SYSTEM_MODE
            ORDER BY Name
            LIMIT 200
        ];
    }

    public static List<PurgeAllowedObject__mdt> getAllowedObjects() {
        return allowedObjects.values();
    }

    public static Schema.DescribeSObjectResult describeAllowed(String objectApiName) {
        if (String.isBlank(objectApiName) || !allowedObjects.containsKey(objectApiName)) {
            throw new PurgeException('Objeto não permitido para expurgo: ' + objectApiName);
        }
        try {
            return Schema.describeSObjects(new List<String>{ objectApiName })[0];
        } catch (Exception e) {
            throw new PurgeException('Objeto não encontrado na org: ' + objectApiName);
        }
    }

    public static Id savePolicy(PurgePolicy__c policy) {
        requirePermission(OPERATOR_PERMISSION);
        if (String.isBlank(policy.Name)) {
            throw new PurgeException('Informe o nome da política.');
        }
        if (policy.BatchSize__c == null || policy.BatchSize__c < 1 || policy.BatchSize__c > MAX_BATCH_SIZE) {
            throw new PurgeException('O tamanho do lote deve ficar entre 1 e ' + MAX_BATCH_SIZE + '.');
        }
        buildQuery(policy);

        PurgePolicy__c saved = policy.Id == null
            ? null
            : [
                  SELECT
                      Name,
                      ObjectApiName__c,
                      RetentionDays__c,
                      BatchSize__c,
                      FiltersJson__c,
                      SavedBy__c,
                      RuleChangedBy__c,
                      LastModifiedById
                  FROM PurgePolicy__c
                  WHERE Id = :policy.Id
                  WITH SYSTEM_MODE
              ];
        if (saved == null || !hasSameRule(saved, policy)) {
            // A aprovação da execução automática vale só para a regra que foi aprovada.
            policy.IsScheduled__c = false;
            policy.ScheduledBy__c = null;
            policy.ScheduledAt__c = null;
            policy.RuleChangedBy__c = UserInfo.getUserId();
        } else if (saved.RuleChangedBy__c == null) {
            // Política anterior a este campo: o último a alterar o registro é o autor mais provável da regra.
            policy.RuleChangedBy__c = saved.LastModifiedById;
        } else if (saved.Name.equals(policy.Name) && saved.SavedBy__c != null) {
            return policy.Id;
        }
        policy.SavedBy__c = UserInfo.getUserId();
        PurgeStore.savePolicy(policy);
        return policy.Id;
    }

    public static Id startDryRun(Id policyId) {
        requirePermission(OPERATOR_PERMISSION);
        PurgePolicy__c policy = [
            SELECT Id, ObjectApiName__c, RetentionDays__c, FiltersJson__c
            FROM PurgePolicy__c
            WHERE Id = :policyId
            WITH SYSTEM_MODE
        ];
        String query = buildQuery(policy);
        requireNoRunning(policy.ObjectApiName__c);

        PurgeRun__c run = new PurgeRun__c(
            Policy__c = policy.Id,
            ObjectApiName__c = policy.ObjectApiName__c,
            Query__c = query,
            Status__c = STATUS_COUNTING,
            MatchedCount__c = 0,
            DeletedCount__c = 0,
            FailedCount__c = 0
        );
        PurgeStore.saveRun(run);
        run.JobId__c = Database.executeBatch(new PurgeBatch(run.Id, query, false), PurgeBatch.COUNT_SCOPE);
        PurgeStore.saveRun(run);
        return run.Id;
    }

    /**
     * @description Exclui exatamente a consulta simulada, mesmo que a política tenha mudado depois.
     **/
    public static void approve(Id runId) {
        requirePermission(APPROVER_PERMISSION);
        PurgeRun__c run = lockRun(runId);

        if (run.Status__c != STATUS_AWAITING_APPROVAL) {
            throw new PurgeException('Esta execução não está aguardando aprovação.');
        }
        Integer windowHours = getApprovalWindowHours();
        if (windowHours == null) {
            throw new PurgeException('O prazo de aprovação não está configurado corretamente.');
        }
        if (run.CountedAt__c < Datetime.now().addHours(-windowHours)) {
            throw new PurgeException('A simulação expirou: o prazo é de ' + windowHours + ' hora(s). Simule novamente.');
        }
        if (!isSandbox() && run.CreatedById == UserInfo.getUserId()) {
            throw new PurgeException('Em produção, quem simulou não pode aprovar a exclusão.');
        }
        if (!describeAllowed(run.ObjectApiName__c).isDeletable()) {
            throw new PurgeException('Você não tem permissão para excluir registros deste objeto.');
        }
        requireNoRunning(run.ObjectApiName__c);

        Integer batchSize = run.Policy__r?.BatchSize__c == null ? 200 : run.Policy__r.BatchSize__c.intValue();
        PurgeRun__c approved = new PurgeRun__c(
            Id = run.Id,
            Status__c = STATUS_DELETING,
            ApprovedBy__c = UserInfo.getUserId(),
            ApprovedAt__c = Datetime.now()
        );
        // Grava antes de iniciar o job: se outra execução do objeto começou ao mesmo tempo, falha aqui.
        PurgeStore.saveRun(approved);
        approved.JobId__c = Database.executeBatch(new PurgeBatch(run.Id, run.Query__c, true), batchSize);
        PurgeStore.saveRun(approved);
    }

    /**
     * @description Simulações que ainda podem ser aprovadas; as vencidas não contam.
     **/
    public static Integer countPendingApprovals() {
        Integer windowHours = getApprovalWindowHours();
        if (windowHours == null) {
            return 0;
        }
        Datetime oldest = Datetime.now().addHours(-windowHours);
        return [
            SELECT COUNT()
            FROM PurgeRun__c
            WHERE Status__c = :STATUS_AWAITING_APPROVAL AND CountedAt__c >= :oldest
            WITH SYSTEM_MODE
        ];
    }

    /**
     * @description Prazo em horas para aprovar uma simulação, ou null se a configuração for inválida.
     **/
    public static Integer getApprovalWindowHours() {
        Integer hours =
            approvalWindowForTest ?? PurgeSetting__mdt.getInstance('Default')?.ApprovalWindowHours__c?.intValue();
        return hours != null && hours >= 1 && hours <= MAX_APPROVAL_WINDOW_HOURS ? hours : null;
    }

    /**
     * @description Chamado ao abrir a tela e pelo job de hora em hora.
     **/
    public static void expireOldSimulations() {
        Integer windowHours = getApprovalWindowHours();
        if (windowHours == null) {
            return;
        }
        Datetime oldest = Datetime.now().addHours(-windowHours);
        List<PurgeRun__c> expired = new List<PurgeRun__c>();
        for (PurgeRun__c run : [
            SELECT Id
            FROM PurgeRun__c
            WHERE Status__c = :STATUS_AWAITING_APPROVAL AND CountedAt__c < :oldest
            WITH SYSTEM_MODE
            LIMIT 200
        ]) {
            expired.add(new PurgeRun__c(Id = run.Id, Status__c = STATUS_EXPIRED, FinishedAt__c = Datetime.now()));
        }
        if (!expired.isEmpty()) {
            PurgeStore.saveRuns(expired);
        }
    }

    public static void cancel(Id runId) {
        requirePermission(OPERATOR_PERMISSION);
        PurgeRun__c run = lockRun(runId);
        Boolean isRunning = RUNNING.contains(run.Status__c);

        if (!isRunning && run.Status__c != STATUS_AWAITING_APPROVAL) {
            throw new PurgeException('Esta execução já foi finalizada.');
        }
        if (isRunning && run.JobId__c != null) {
            System.abortJob(run.JobId__c);
        }
        PurgeStore.saveRun(
            new PurgeRun__c(Id = run.Id, Status__c = STATUS_CANCELLED, FinishedAt__c = Datetime.now())
        );
    }

    /**
     * @description Ativar exige aprovador e simulação da versão atual; desativar é sempre permitido ao operador.
     **/
    public static void setSchedule(Id policyId, Boolean isEnabled) {
        requirePermission(isEnabled ? APPROVER_PERMISSION : OPERATOR_PERMISSION);
        PurgePolicy__c policy = [
            SELECT Id, ObjectApiName__c, RetentionDays__c, FiltersJson__c, LastModifiedDate, SavedBy__c, RuleChangedBy__c
            FROM PurgePolicy__c
            WHERE Id = :policyId
            WITH SYSTEM_MODE
            FOR UPDATE
        ];
        if (isEnabled) {
            requireSchedulable(policy);
            scheduleJob();
        }
        PurgeStore.savePolicy(
            new PurgePolicy__c(
                Id = policy.Id,
                IsScheduled__c = isEnabled,
                ScheduledBy__c = isEnabled ? UserInfo.getUserId() : null,
                ScheduledAt__c = isEnabled ? Datetime.now() : null
            )
        );
    }

    /**
     * @description Hora configurada (0 a 23, no fuso da org) ou null se a configuração for inválida.
     **/
    public static Integer getDailyHour() {
        Integer hour = dailyHourForTest ?? PurgeSetting__mdt.getInstance('Default')?.DailyHour__c?.intValue();
        return hour != null && hour >= 0 && hour <= 23 ? hour : null;
    }

    public static String getTimeZone() {
        return organization.TimeZoneSidKey;
    }

    public static Datetime getNextScheduledRun() {
        Integer dailyHour = getDailyHour();
        Integer jobs = [SELECT COUNT() FROM CronTrigger WHERE CronJobDetail.Name = :JOB_NAME WITH SYSTEM_MODE];
        if (dailyHour == null || jobs == 0) {
            return null;
        }
        Long hourInMs = 3600000L;
        Datetime candidate = Datetime.newInstance((Datetime.now().getTime() / hourInMs + 1) * hourInMs);
        for (Integer i = 0; i < 25; i++) {
            if (getHour(candidate) == dailyHour) {
                return candidate;
            }
            candidate = candidate.addHours(1);
        }
        return null;
    }

    public static void startScheduledRunsIfDue() {
        if (getHour(Datetime.now()) == getDailyHour()) {
            startScheduledRuns();
        } else {
            resumeScheduledRuns();
        }
    }

    /**
     * @description Continua o ciclo diário interrompido: um job cancelado ou que falha no start não chama
     *              finish, que iniciaria a política seguinte. Só retoma um ciclo que já começou, sem repetir
     *              políticas nem incluir as ativadas depois do início.
     **/
    private static void resumeScheduledRuns() {
        Datetime cycleStart = getCycleStart();
        if (cycleStart == null) {
            return;
        }
        syncInterruptedRuns();
        Integer started = [
            SELECT COUNT()
            FROM PurgeRun__c
            WHERE IsScheduled__c = TRUE AND CreatedDate >= :cycleStart
            WITH SYSTEM_MODE
        ];
        Integer running = [
            SELECT COUNT()
            FROM PurgeRun__c
            WHERE IsScheduled__c = TRUE AND Status__c IN :RUNNING
            WITH SYSTEM_MODE
        ];
        if (started == 0 || running > 0) {
            return;
        }
        List<Id> policyIds = new List<Id>();
        for (PurgePolicy__c policy : [
            SELECT Id
            FROM PurgePolicy__c
            WHERE
                IsScheduled__c = TRUE
                AND ScheduledAt__c < :cycleStart
                AND Id NOT IN (
                    SELECT Policy__c
                    FROM PurgeRun__c
                    WHERE IsScheduled__c = TRUE AND CreatedDate >= :cycleStart AND Policy__c != NULL
                )
            WITH SYSTEM_MODE
            ORDER BY ObjectApiName__c, Name
            LIMIT :MAX_SCHEDULED_POLICIES
        ]) {
            policyIds.add(policy.Id);
        }
        startNextScheduled(policyIds);
    }

    /**
     * @description Início da hora configurada mais recente, no fuso da org, ou null se a configuração for inválida.
     **/
    private static Datetime getCycleStart() {
        Integer dailyHour = getDailyHour();
        if (dailyHour == null) {
            return null;
        }
        Long minuteInMs = 60000L;
        Datetime candidate = Datetime.newInstance(Datetime.now().getTime() / minuteInMs * minuteInMs);
        candidate = candidate.addMinutes(-Integer.valueOf(candidate.format('m', getTimeZone())));
        for (Integer i = 0; i < 25; i++) {
            if (getHour(candidate) == dailyHour) {
                return candidate;
            }
            candidate = candidate.addHours(-1);
        }
        return null;
    }

    @TestVisible
    private static Integer getHour(Datetime value) {
        return Integer.valueOf(value.format('H', getTimeZone()));
    }

    private static void startScheduledRuns() {
        syncInterruptedRuns();
        List<Id> policyIds = new List<Id>();
        for (PurgePolicy__c policy : [
            SELECT Id
            FROM PurgePolicy__c
            WHERE IsScheduled__c = TRUE
            WITH SYSTEM_MODE
            ORDER BY ObjectApiName__c, Name
            LIMIT :MAX_SCHEDULED_POLICIES
        ]) {
            policyIds.add(policy.Id);
        }
        startNextScheduled(policyIds);
    }

    /**
     * @description Uma política por vez: PurgeBatch chama este método ao terminar, com as que faltam.
     *              Uma política com problema é registrada como falha e não impede as seguintes.
     **/
    public static void startNextScheduled(List<Id> policyIds) {
        List<Id> remaining = new List<Id>(policyIds);
        while (!remaining.isEmpty()) {
            Id policyId = remaining.remove(0);
            List<PurgePolicy__c> found = [
                SELECT
                    Id,
                    ObjectApiName__c,
                    RetentionDays__c,
                    BatchSize__c,
                    FiltersJson__c,
                    ScheduledBy__c,
                    ScheduledBy__r.IsActive,
                    ScheduledAt__c
                FROM PurgePolicy__c
                WHERE Id = :policyId AND IsScheduled__c = TRUE
                WITH SYSTEM_MODE
            ];
            if (found.isEmpty()) {
                continue;
            }
            try {
                startScheduled(found[0], remaining);
                return;
            } catch (Exception e) {
                PurgeStore.saveRun(
                    new PurgeRun__c(
                        Policy__c = policyId,
                        ObjectApiName__c = found[0].ObjectApiName__c,
                        IsScheduled__c = true,
                        Status__c = STATUS_FAILED,
                        ErrorSummary__c = e.getMessage(),
                        FinishedAt__c = Datetime.now()
                    )
                );
            }
        }
    }

    private static void startScheduled(PurgePolicy__c policy, List<Id> remaining) {
        if (policy.ScheduledBy__c == null || !policy.ScheduledBy__r.IsActive) {
            throw new PurgeException('Quem aprovou a execução automática não está mais ativo. Aprove novamente.');
        }
        String query = buildQuery(policy);
        requireNoRunning(policy.ObjectApiName__c);

        PurgeRun__c run = new PurgeRun__c(
            Policy__c = policy.Id,
            ObjectApiName__c = policy.ObjectApiName__c,
            Query__c = query,
            Status__c = STATUS_DELETING,
            IsScheduled__c = true,
            ApprovedBy__c = policy.ScheduledBy__c,
            ApprovedAt__c = policy.ScheduledAt__c,
            MatchedCount__c = 0,
            DeletedCount__c = 0,
            FailedCount__c = 0
        );
        PurgeStore.saveRun(run);
        run.JobId__c = Database.executeBatch(
            new PurgeBatch(run.Id, query, true, remaining),
            policy.BatchSize__c.intValue()
        );
        PurgeStore.saveRun(run);
    }

    private static void requireSchedulable(PurgePolicy__c policy) {
        buildQuery(policy);
        if (getDailyHour() == null) {
            throw new PurgeException('O horário da execução diária não está configurado corretamente.');
        }
        if (!isSandbox()) {
            requireDifferentAuthor(policy);
        }
        if (!describeAllowed(policy.ObjectApiName__c).isDeletable()) {
            throw new PurgeException('Você não tem permissão para excluir registros deste objeto.');
        }
        Integer simulations = [
            SELECT COUNT()
            FROM PurgeRun__c
            WHERE
                Policy__c = :policy.Id
                AND IsScheduled__c = FALSE
                AND CountedAt__c != NULL
                AND Status__c != :STATUS_FAILED
                AND CreatedDate >= :policy.LastModifiedDate
            WITH SYSTEM_MODE
        ];
        if (simulations == 0) {
            throw new PurgeException('Simule a versão atual da política antes de ativar a execução automática.');
        }
        Integer scheduled = [
            SELECT COUNT()
            FROM PurgePolicy__c
            WHERE IsScheduled__c = TRUE AND Id != :policy.Id
            WITH SYSTEM_MODE
        ];
        if (scheduled >= MAX_SCHEDULED_POLICIES) {
            throw new PurgeException('O limite é de ' + MAX_SCHEDULED_POLICIES + ' políticas automáticas.');
        }
    }

    /**
     * @description Bloqueia quem salvou por último e quem definiu a regra: renomear a política não libera o autor.
     *              Não usa LastModifiedById porque ativar ou desativar também altera o registro.
     **/
    private static void requireDifferentAuthor(PurgePolicy__c policy) {
        if (policy.SavedBy__c == null || policy.RuleChangedBy__c == null) {
            throw new PurgeException('Não há registro de quem salvou a política. Salve-a e simule novamente.');
        }
        if (policy.SavedBy__c == UserInfo.getUserId() || policy.RuleChangedBy__c == UserInfo.getUserId()) {
            throw new PurgeException(
                'Em produção, quem salvou a política ou alterou a regra não pode ativar a execução automática.'
            );
        }
    }

    /**
     * @description Garante um único job com a frequência atual, substituindo o de versões anteriores.
     **/
    public static void scheduleJob() {
        requirePermission(APPROVER_PERMISSION);
        for (CronTrigger job : [
            SELECT Id, CronExpression
            FROM CronTrigger
            WHERE CronJobDetail.Name = :JOB_NAME
            WITH SYSTEM_MODE
        ]) {
            if (job.CronExpression == JOB_CRON) {
                return;
            }
            System.abortJob(job.Id);
        }
        System.schedule(JOB_NAME, JOB_CRON, new PurgeScheduler());
    }

    // equals, e não ==, porque a comparação de textos com == ignora maiúsculas e minúsculas.
    private static Boolean hasSameRule(PurgePolicy__c saved, PurgePolicy__c policy) {
        return saved.ObjectApiName__c == policy.ObjectApiName__c &&
            saved.RetentionDays__c == policy.RetentionDays__c &&
            saved.BatchSize__c == policy.BatchSize__c &&
            (saved.FiltersJson__c ?? '').equals(policy.FiltersJson__c ?? '');
    }

    /**
     * @description Um job que falha no start ou é abortado no Setup não chama finish; corrige o status aqui.
     **/
    public static void syncInterruptedRuns() {
        Map<Id, PurgeRun__c> runByJob = new Map<Id, PurgeRun__c>();
        for (PurgeRun__c run : [
            SELECT Id, JobId__c
            FROM PurgeRun__c
            WHERE Status__c IN :RUNNING AND JobId__c != NULL
            WITH SYSTEM_MODE
            LIMIT 200
        ]) {
            runByJob.put(Id.valueOf(run.JobId__c), run);
        }
        if (runByJob.isEmpty()) {
            return;
        }

        List<PurgeRun__c> interrupted = new List<PurgeRun__c>();
        for (AsyncApexJob job : [
            SELECT Id, Status, ExtendedStatus
            FROM AsyncApexJob
            WHERE Id IN :runByJob.keySet() AND Status IN ('Failed', 'Aborted')
            WITH SYSTEM_MODE
        ]) {
            interrupted.add(
                new PurgeRun__c(
                    Id = runByJob.get(job.Id).Id,
                    Status__c = STATUS_FAILED,
                    ErrorSummary__c = 'Job ' + job.Status + ': ' + job.ExtendedStatus,
                    FinishedAt__c = Datetime.now()
                )
            );
        }
        PurgeStore.saveRuns(interrupted);
    }

    private static String buildQuery(PurgePolicy__c policy) {
        Schema.DescribeSObjectResult describe = describeAllowed(policy.ObjectApiName__c);
        Decimal minimum = allowedObjects.get(policy.ObjectApiName__c).MinRetentionDays__c;
        if (minimum == null) {
            throw new PurgeException('O objeto não tem retenção mínima configurada.');
        }
        if (policy.RetentionDays__c == null || policy.RetentionDays__c < minimum) {
            throw new PurgeException('A retenção mínima para este objeto é de ' + minimum.intValue() + ' dias.');
        }
        return PurgeQueryBuilder.build(
            describe,
            Datetime.now().addDays(-policy.RetentionDays__c.intValue()),
            PurgeQueryBuilder.parse(policy.FiltersJson__c)
        );
    }

    private static PurgeRun__c lockRun(Id runId) {
        return [
            SELECT Id, Status__c, Query__c, ObjectApiName__c, CountedAt__c, JobId__c, CreatedById, Policy__r.BatchSize__c
            FROM PurgeRun__c
            WHERE Id = :runId
            WITH SYSTEM_MODE
            FOR UPDATE
        ];
    }

    // Verificação antecipada; quem garante a regra em pedidos simultâneos é PurgeRun__c.RunningKey__c.
    private static void requireNoRunning(String objectApiName) {
        Integer running = [
            SELECT COUNT()
            FROM PurgeRun__c
            WHERE ObjectApiName__c = :objectApiName AND Status__c IN :RUNNING
            WITH SYSTEM_MODE
        ];
        if (running > 0) {
            throw new PurgeException(ALREADY_RUNNING);
        }
    }

    private static Boolean isSandbox() {
        if (sandboxForTest != null) {
            return sandboxForTest;
        }
        return organization.IsSandbox;
    }

    private static Organization organization {
        get {
            if (organization == null) {
                organization = [SELECT IsSandbox, TimeZoneSidKey FROM Organization WITH SYSTEM_MODE LIMIT 1];
            }
            return organization;
        }
        set;
    }
}
