/**
 * @description Testes do app de Expurgo. Usa PurgePolicy__c como objeto alvo para não depender
 *              dos gatilhos e campos obrigatórios dos objetos de negócio.
 **/
@IsTest
private class PurgeTest {
    private static final String TARGET = 'PurgePolicy__c';

    private static void configure(Set<String> permissions, Boolean isSandbox) {
        PurgeService.permissionsForTest = permissions;
        PurgeService.sandboxForTest = isSandbox;
        PurgeService.dailyHourForTest = PurgeService.getHour(Datetime.now());
        PurgeService.approvalWindowForTest = 24;
        PurgeService.allowedObjects = new Map<String, PurgeAllowedObject__mdt>{
            TARGET => new PurgeAllowedObject__mdt(
                ObjectApiName__c = TARGET,
                MinRetentionDays__c = 90,
                IsActive__c = true
            )
        };
    }

    private static void configure() {
        configure(new Set<String>{ PurgeService.OPERATOR_PERMISSION, PurgeService.APPROVER_PERMISSION }, true);
    }

    // 3 antigos que casam com o filtro, 1 antigo que não casa e 1 recente que casa.
    private static void createTargets() {
        List<PurgePolicy__c> records = new List<PurgePolicy__c>{
            new PurgePolicy__c(Name = 'APAGAR 1'),
            new PurgePolicy__c(Name = 'APAGAR 2'),
            new PurgePolicy__c(Name = 'APAGAR 3'),
            new PurgePolicy__c(Name = 'MANTER antigo'),
            new PurgePolicy__c(Name = 'APAGAR recente')
        };
        PurgeStore.savePolicies(records);
        for (Integer i = 0; i < 4; i++) {
            Test.setCreatedDate(records[i].Id, Datetime.now().addDays(-200));
        }
    }

    private static String filters() {
        return JSON.serialize(
            new List<PurgeQueryBuilder.Filter>{ new PurgeQueryBuilder.Filter('Name', 'contains', 'APAGAR') }
        );
    }

    private static Id createPolicy() {
        return PurgeController.savePolicy(null, 'Política', TARGET, 90, 200, filters());
    }

    private static PurgeRun__c createSimulatedRun(Datetime countedAt) {
        PurgeRun__c run = new PurgeRun__c(
            Policy__c = createPolicy(),
            ObjectApiName__c = TARGET,
            Status__c = PurgeService.STATUS_AWAITING_APPROVAL,
            MatchedCount__c = 3,
            CountedAt__c = countedAt,
            Query__c = PurgeQueryBuilder.build(
                PurgePolicy__c.SObjectType.getDescribe(),
                Datetime.now().addDays(-90),
                PurgeQueryBuilder.parse(filters())
            )
        );
        PurgeStore.saveRun(run);
        return run;
    }

    private static PurgeRun__c reload(Id runId) {
        return [
            SELECT Status__c, MatchedCount__c, DeletedCount__c, FailedCount__c, ApprovedBy__c, ErrorSummary__c
            FROM PurgeRun__c
            WHERE Id = :runId
            WITH SYSTEM_MODE
        ];
    }

    private static void assertApprovalFails(Id runId, String expected) {
        try {
            PurgeController.approveRun(runId);
            Assert.fail('A aprovação deveria falhar.');
        } catch (AuraHandledException e) {
            Assert.isTrue(e.getMessage().contains(expected), e.getMessage());
        }
        Assert.areEqual(PurgeService.STATUS_AWAITING_APPROVAL, reload(runId).Status__c);
    }

    @IsTest
    static void dryRunCountsWithoutDeleting() {
        configure();
        createTargets();
        Id policyId = createPolicy();

        Test.startTest();
        Id runId = PurgeController.startDryRun(policyId);
        Test.stopTest();

        PurgeRun__c run = reload(runId);
        Assert.areEqual(PurgeService.STATUS_AWAITING_APPROVAL, run.Status__c, 'Erros: ' + run.ErrorSummary__c);
        Assert.areEqual(3, run.MatchedCount__c);
        Assert.areEqual(6, [SELECT COUNT() FROM PurgePolicy__c WITH SYSTEM_MODE], 'A simulação não pode excluir.');

        List<PurgeController.SampleRow> sample = PurgeController.getSample(runId);
        Assert.areEqual(3, sample.size());
        for (PurgeController.SampleRow row : sample) {
            Assert.isTrue(row.name.startsWith('APAGAR'), row.name);
            Assert.areEqual(UserInfo.getName(), row.createdBy);
            Assert.areEqual(UserInfo.getName(), row.lastModifiedBy);
            Assert.isNotNull(row.createdDate);
            Assert.isNotNull(row.systemModstamp);
        }
        Assert.areEqual(1, PurgeController.getRuns(1, null, null, null).runs.size());
    }

    @IsTest
    static void approvalDeletesOnlyMatchingRecords() {
        configure();
        createTargets();
        PurgeRun__c run = createSimulatedRun(Datetime.now());

        Test.startTest();
        PurgeController.approveRun(run.Id);
        Test.stopTest();

        PurgeRun__c result = reload(run.Id);
        Assert.areEqual(PurgeService.STATUS_COMPLETED, result.Status__c, 'Erros: ' + result.ErrorSummary__c);
        Assert.areEqual(3, result.DeletedCount__c);
        Assert.areEqual(0, result.FailedCount__c);
        Assert.areEqual(UserInfo.getUserId(), result.ApprovedBy__c);

        Set<String> remaining = new Set<String>();
        for (PurgePolicy__c record : [SELECT Name FROM PurgePolicy__c WITH SYSTEM_MODE]) {
            remaining.add(record.Name);
        }
        Assert.areEqual(new Set<String>{ 'MANTER antigo', 'APAGAR recente', 'Política' }, remaining);
    }

    @IsTest
    static void approvalIsBlockedWhenUnsafe() {
        configure();
        PurgeRun__c expired = createSimulatedRun(Datetime.now().addHours(-25));
        PurgeRun__c valid = createSimulatedRun(Datetime.now());

        assertApprovalFails(expired.Id, '24 hora');
        Assert.areEqual(1, PurgeController.getRuns(1, null, null, null).pendingApprovals, 'A simulação vencida não conta.');
        Assert.areEqual(PurgeService.STATUS_EXPIRED, reload(expired.Id).Status__c);
        Assert.areEqual(PurgeService.STATUS_AWAITING_APPROVAL, reload(valid.Id).Status__c);

        configure(new Set<String>{ PurgeService.OPERATOR_PERMISSION }, true);
        assertApprovalFails(valid.Id, 'permissão');

        configure(new Set<String>{ PurgeService.APPROVER_PERMISSION }, false);
        assertApprovalFails(valid.Id, 'Em produção');
    }

    @IsTest
    static void invalidPoliciesAreRejected() {
        configure();
        List<List<Object>> cases = new List<List<Object>>{
            new List<Object>{ 'Account', 90, 200, '[]', 'não permitido' },
            new List<Object>{ TARGET, 89, 200, '[]', 'retenção mínima' },
            new List<Object>{ TARGET, 90, 5000, '[]', 'tamanho do lote' },
            new List<Object>{ TARGET, 90, 200, '[{"field":"Nope__c","operator":"eq","value":"x"}]', 'Campo' },
            new List<Object>{ TARGET, 90, 200, '[{"field":"Name","operator":"lt","value":"x"}]', 'Operador' },
            new List<Object>{ TARGET, 90, 200, '[{"field":"Name","operator":"eq","value":""}]', 'valor' },
            new List<Object>{ TARGET, 90, 200, '[{"field":"OwnerId","operator":"eq","value":"x"}]', 'Valor inválido' }
        };
        for (List<Object> item : cases) {
            try {
                PurgeController.savePolicy(
                    null,
                    'X',
                    (String) item[0],
                    (Integer) item[1],
                    (Integer) item[2],
                    (String) item[3]
                );
                Assert.fail('Deveria falhar: ' + item);
            } catch (AuraHandledException e) {
                Assert.isTrue(e.getMessage().contains((String) item[4]), e.getMessage());
            }
        }
        Assert.areEqual(0, PurgeController.getPolicies().size());
    }

    @IsTest
    static void queryBuilderEscapesAndFormatsValues() {
        String query = PurgeQueryBuilder.build(
            PurgePolicy__c.SObjectType.getDescribe(),
            Datetime.newInstanceGmt(2026, 1, 2, 3, 4, 5),
            new List<PurgeQueryBuilder.Filter>{
                new PurgeQueryBuilder.Filter('Name', 'eq', '\\\' OR Name != \''),
                new PurgeQueryBuilder.Filter('Name', 'contains', '50%_'),
                new PurgeQueryBuilder.Filter('Name', 'notBlank', null),
                new PurgeQueryBuilder.Filter('IsDeleted', 'eq', 'false'),
                new PurgeQueryBuilder.Filter('LastModifiedDate', 'gte', '2026-01-01T03:00:00.000Z'),
                new PurgeQueryBuilder.Filter('OwnerId', 'ne', UserInfo.getUserId())
            }
        );
        Assert.isTrue(query.contains('CreatedDate < 2026-01-02T03:04:05Z'), query);
        Assert.isTrue(query.contains('Name = \'\\\\\\\' OR Name != \\\'\''), query);
        Assert.isTrue(query.contains('LIKE \'%50\\%\\_%\''), query);
        Assert.isTrue(query.contains('LastModifiedDate >= 2026-01-01T03:00:00Z'), query);
        Assert.areEqual(0, Database.query(query, AccessLevel.SYSTEM_MODE).size());
    }

    @IsTest
    static void waitingRunCanBeCancelledOnce() {
        configure();
        PurgeRun__c run = createSimulatedRun(Datetime.now());

        PurgeController.cancelRun(run.Id);
        Assert.areEqual(PurgeService.STATUS_CANCELLED, reload(run.Id).Status__c);

        try {
            PurgeController.cancelRun(run.Id);
            Assert.fail('Não deveria cancelar duas vezes.');
        } catch (AuraHandledException e) {
            Assert.isTrue(e.getMessage().contains('finalizada'), e.getMessage());
        }
    }

    @IsTest
    static void runningJobBlocksAnotherAndCanBeStopped() {
        configure();
        Id policyId = createPolicy();

        Test.startTest();
        Id runId = PurgeController.startDryRun(policyId);
        try {
            PurgeController.startDryRun(policyId);
            Assert.fail('Não deveria iniciar duas execuções para o mesmo objeto.');
        } catch (AuraHandledException e) {
            Assert.isTrue(e.getMessage().contains('em andamento'), e.getMessage());
        }
        PurgeController.cancelRun(runId);
        Test.stopTest();

        Assert.areEqual(PurgeService.STATUS_CANCELLED, reload(runId).Status__c);
    }

    private static void assertRunIsBlocked(PurgeRun__c run) {
        try {
            PurgeStore.saveRun(run);
            Assert.fail('Não deveria gravar duas execuções em andamento para o mesmo objeto.');
        } catch (PurgeException e) {
            Assert.areEqual(PurgeService.ALREADY_RUNNING, e.getMessage());
        }
    }

    // Grava direto em PurgeStore para reproduzir pedidos simultâneos, que passam juntos por requireNoRunning.
    @IsTest
    static void databaseBlocksSimultaneousRuns() {
        configure();
        PurgeRun__c waiting = createSimulatedRun(Datetime.now());
        PurgeRun__c first = new PurgeRun__c(ObjectApiName__c = TARGET, Status__c = PurgeService.STATUS_COUNTING);
        PurgeStore.saveRun(first);
        PurgeStore.saveRun(new PurgeRun__c(ObjectApiName__c = 'Account', Status__c = PurgeService.STATUS_DELETING));

        assertRunIsBlocked(new PurgeRun__c(ObjectApiName__c = TARGET, Status__c = PurgeService.STATUS_DELETING));
        assertRunIsBlocked(
            new PurgeRun__c(ObjectApiName__c = TARGET.toLowerCase(), Status__c = PurgeService.STATUS_COUNTING)
        );
        PurgeRun__c approved = new PurgeRun__c(Id = waiting.Id, Status__c = PurgeService.STATUS_DELETING);
        assertRunIsBlocked(approved);
        Assert.areEqual(PurgeService.STATUS_AWAITING_APPROVAL, reload(waiting.Id).Status__c);

        // Atualizar o andamento mantém o bloqueio; finalizar libera.
        PurgeStore.saveRun(new PurgeRun__c(Id = first.Id, MatchedCount__c = 1));
        assertRunIsBlocked(approved);
        PurgeStore.saveRun(new PurgeRun__c(Id = first.Id, Status__c = PurgeService.STATUS_FAILED));
        PurgeStore.saveRun(approved);
        Assert.areEqual(PurgeService.STATUS_DELETING, reload(waiting.Id).Status__c);
    }

    @IsTest
    static void jobAbortedOutsideTheAppIsMarkedAsFailed() {
        configure();
        Id policyId = createPolicy();

        Test.startTest();
        Id runId = PurgeController.startDryRun(policyId);
        System.abortJob([SELECT JobId__c FROM PurgeRun__c WHERE Id = :runId WITH SYSTEM_MODE].JobId__c);
        PurgeController.getRuns(1, null, null, null);
        Test.stopTest();

        Assert.areEqual(PurgeService.STATUS_FAILED, reload(runId).Status__c);
    }

    @IsTest
    static void configuredObjectsProduceValidQueries() {
        configure();
        PurgeService.allowedObjects = null;

        List<PurgeController.ObjectInfo> objects = PurgeController.getContext().objects;
        Assert.isFalse(objects.isEmpty());
        for (PurgeController.ObjectInfo item : objects) {
            Assert.isTrue(item.minRetentionDays > 0, item.value);
            String query = PurgeQueryBuilder.build(
                PurgeService.describeAllowed(item.value),
                Datetime.now(),
                new List<PurgeQueryBuilder.Filter>()
            );
            Assert.areEqual(0, Database.query(query, AccessLevel.SYSTEM_MODE).size());
        }
    }

    private static PurgePolicy__c reloadPolicy(Id policyId) {
        return [SELECT IsScheduled__c, ScheduledBy__c FROM PurgePolicy__c WHERE Id = :policyId WITH SYSTEM_MODE];
    }

    private static void assertScheduleFails(Id policyId, String expected) {
        try {
            PurgeController.setSchedule(policyId, true);
            Assert.fail('A ativação deveria falhar.');
        } catch (AuraHandledException e) {
            Assert.isTrue(e.getMessage().contains(expected), e.getMessage());
        }
        Assert.isFalse(reloadPolicy(policyId).IsScheduled__c);
    }

    @IsTest
    static void dailyJobDeletesAndSurvivesABrokenPolicy() {
        configure();
        createTargets();
        // 'Account' não está na lista permitida nos testes e é processado antes, por ordem de objeto.
        PurgeStore.savePolicy(
            new PurgePolicy__c(
                Name = 'Quebrada',
                ObjectApiName__c = 'Account',
                RetentionDays__c = 90,
                BatchSize__c = 200,
                IsScheduled__c = true,
                ScheduledBy__c = UserInfo.getUserId()
            )
        );
        PurgeStore.savePolicy(
            new PurgePolicy__c(
                Name = 'Política',
                ObjectApiName__c = TARGET,
                RetentionDays__c = 90,
                BatchSize__c = 200,
                FiltersJson__c = filters(),
                IsScheduled__c = true,
                ScheduledBy__c = UserInfo.getUserId()
            )
        );
        PurgeStore.savePolicy(
            new PurgePolicy__c(
                Name = 'Desligada',
                ObjectApiName__c = TARGET,
                RetentionDays__c = 90,
                BatchSize__c = 200,
                FiltersJson__c = '[]'
            )
        );

        Test.startTest();
        new PurgeScheduler().execute(null);
        Test.stopTest();

        Map<String, PurgeRun__c> runByObject = new Map<String, PurgeRun__c>();
        for (PurgeRun__c run : [
            SELECT ObjectApiName__c, Status__c, MatchedCount__c, DeletedCount__c, ErrorSummary__c, ApprovedBy__c
            FROM PurgeRun__c
            WHERE IsScheduled__c = TRUE
            WITH SYSTEM_MODE
        ]) {
            runByObject.put(run.ObjectApiName__c, run);
        }
        Assert.areEqual(2, runByObject.size());
        Assert.areEqual(PurgeService.STATUS_FAILED, runByObject.get('Account').Status__c);
        Assert.isTrue(runByObject.get('Account').ErrorSummary__c.contains('não permitido'));

        PurgeRun__c done = runByObject.get(TARGET);
        Assert.areEqual(PurgeService.STATUS_COMPLETED, done.Status__c, 'Erros: ' + done.ErrorSummary__c);
        Assert.areEqual(3, done.DeletedCount__c);
        Assert.areEqual(3, done.MatchedCount__c);
        Assert.areEqual(UserInfo.getUserId(), done.ApprovedBy__c);
        Assert.areEqual(1, [SELECT COUNT() FROM PurgePolicy__c WHERE Name = 'MANTER antigo' WITH SYSTEM_MODE]);

        PurgeController.ScheduleOverview overview = PurgeController.getScheduleOverview();
        Assert.areEqual(2, overview.policies.size(), 'A política desligada não aparece.');
        PurgeController.ScheduledPolicy broken = overview.policies[0];
        Assert.areEqual('Quebrada', broken.name);
        Assert.isTrue(broken.problem.contains('não permitido'), broken.problem);
        PurgeController.ScheduledPolicy healthy = overview.policies[1];
        Assert.isNull(healthy.problem);
        Assert.isTrue(healthy.filters.contains('contém APAGAR'), healthy.filters);
        Assert.areEqual(PurgeService.STATUS_COMPLETED, healthy.lastRunStatus);
        Assert.areEqual(3, healthy.lastRunDeleted);
    }

    @IsTest
    static void jobOnlyWorksAtTheConfiguredHour() {
        configure();
        createTargets();
        PurgeStore.savePolicy(
            new PurgePolicy__c(
                Name = 'Política',
                ObjectApiName__c = TARGET,
                RetentionDays__c = 90,
                BatchSize__c = 200,
                FiltersJson__c = filters(),
                IsScheduled__c = true,
                ScheduledBy__c = UserInfo.getUserId()
            )
        );
        PurgeService.dailyHourForTest = Math.mod(PurgeService.getHour(Datetime.now()) + 5, 24);

        Test.startTest();
        new PurgeScheduler().execute(null);
        PurgeService.dailyHourForTest = 24;
        new PurgeScheduler().execute(null);
        Test.stopTest();

        Assert.areEqual(0, [SELECT COUNT() FROM PurgeRun__c WITH SYSTEM_MODE]);
        Assert.areEqual(6, [SELECT COUNT() FROM PurgePolicy__c WITH SYSTEM_MODE]);
        Assert.areEqual(1, PurgeController.getContext().configurationErrors.size(), 'Hora 24 é inválida.');
    }

    @IsTest
    static void runsAreSplitIntoPages() {
        configure();
        Assert.areEqual(1, PurgeController.getRuns(1, null, null, null).totalPages, 'Sem execuções, existe uma página vazia.');

        List<PurgeRun__c> runs = new List<PurgeRun__c>();
        for (Integer i = 0; i < 23; i++) {
            runs.add(new PurgeRun__c(ObjectApiName__c = TARGET, Status__c = PurgeService.STATUS_CANCELLED));
        }
        PurgeStore.saveRuns(runs);

        Set<Id> seen = new Set<Id>();
        List<Integer> sizes = new List<Integer>();
        for (Integer pageNumber = 1; pageNumber <= 3; pageNumber++) {
            PurgeController.RunPage result = PurgeController.getRuns(pageNumber, null, null, null);
            Assert.areEqual(3, result.totalPages);
            Assert.areEqual(23, result.totalRuns);
            sizes.add(result.runs.size());
            for (PurgeRun__c run : result.runs) {
                seen.add(run.Id);
            }
        }
        Assert.areEqual(new List<Integer>{ 10, 10, 3 }, sizes);
        Assert.areEqual(23, seen.size(), 'Nenhuma execução se repete ou some entre as páginas.');
        Assert.areEqual(3, PurgeController.getRuns(99, null, null, null).pageNumber, 'Página inexistente vai para a última.');
        Assert.areEqual(1, PurgeController.getRuns(0, null, null, null).pageNumber);
    }

    @IsTest
    static void runsAreFilteredBeforePaging() {
        configure();
        String cancelled = PurgeService.STATUS_CANCELLED;
        String completed = PurgeService.STATUS_COMPLETED;
        List<PurgeRun__c> runs = new List<PurgeRun__c>();
        for (Integer i = 0; i < 12; i++) {
            runs.add(new PurgeRun__c(ObjectApiName__c = TARGET, Status__c = cancelled));
        }
        runs.add(new PurgeRun__c(ObjectApiName__c = TARGET, Status__c = completed, IsScheduled__c = true));
        runs.add(new PurgeRun__c(ObjectApiName__c = 'Account', Status__c = completed));
        PurgeStore.saveRuns(runs);

        PurgeController.RunPage all = PurgeController.getRuns(1, null, null, null);
        Assert.areEqual(14, all.totalRuns);
        Assert.areEqual(new List<String>{ 'Account', TARGET }, all.objects);

        PurgeController.RunPage byStatus = PurgeController.getRuns(2, cancelled, null, null);
        Assert.areEqual(12, byStatus.totalRuns);
        Assert.areEqual(2, byStatus.totalPages);
        Assert.areEqual(2, byStatus.runs.size());
        Assert.areEqual(2, byStatus.objects.size(), 'As opções não dependem do filtro aplicado.');

        Assert.areEqual(1, PurgeController.getRuns(1, null, 'Account', null).totalRuns);
        Assert.areEqual(1, PurgeController.getRuns(1, null, null, true).totalRuns);
        Assert.areEqual(13, PurgeController.getRuns(1, null, null, false).totalRuns);
        Assert.areEqual(runs[12].Id, PurgeController.getRuns(1, completed, TARGET, true).runs[0].Id);
        Assert.areEqual(0, PurgeController.getRuns(1, cancelled, 'Account', null).totalRuns);
        Assert.areEqual(0, PurgeController.getRuns(1, 'x\' OR Name != \'', null, null).totalRuns);

        Set<String> statuses = new Set<String>();
        for (PurgeController.Option item : PurgeController.getContext().runStatuses) {
            statuses.add(item.value);
        }
        Assert.isTrue(statuses.containsAll(new Set<String>{ cancelled, completed, PurgeService.STATUS_EXPIRED }));
    }

    @IsTest
    static void approversComeFromThePermissionSet() {
        configure();
        Id userId = UserInfo.getUserId();
        Id permissionSetId = [SELECT Id FROM PermissionSet WHERE Name = 'Purge_Approver' WITH SYSTEM_MODE].Id;
        System.runAs(new User(Id = userId)) {
            delete as system [
                SELECT Id
                FROM PermissionSetAssignment
                WHERE AssigneeId = :userId AND PermissionSetId = :permissionSetId
                WITH SYSTEM_MODE
            ];
            Assert.isFalse(isApprover(userId), 'Sem o conjunto de permissões, não é aprovador.');
            insert as system new PermissionSetAssignment(AssigneeId = userId, PermissionSetId = permissionSetId);
            Assert.isTrue(isApprover(userId), 'Com o conjunto de permissões, é aprovador.');
        }
    }

    private static Boolean isApprover(Id userId) {
        for (PurgeController.Approver item : PurgeController.getApprovers()) {
            if (item.id == userId) {
                return true;
            }
        }
        return false;
    }

    @IsTest
    static void approvalWindowComesFromTheSetting() {
        configure();
        PurgeRun__c run = createSimulatedRun(Datetime.now().addHours(-3));

        PurgeService.approvalWindowForTest = 0;
        assertApprovalFails(run.Id, 'não está configurado');
        Assert.areEqual(1, PurgeController.getContext().configurationErrors.size());

        PurgeService.approvalWindowForTest = 4;
        new PurgeScheduler().execute(null);
        Assert.areEqual(PurgeService.STATUS_AWAITING_APPROVAL, reload(run.Id).Status__c);

        PurgeService.approvalWindowForTest = 2;
        new PurgeScheduler().execute(null);
        Assert.areEqual(PurgeService.STATUS_EXPIRED, reload(run.Id).Status__c, 'O job também expira.');
    }

    @IsTest
    static void deployedSettingIsValid() {
        PurgeService.dailyHourForTest = null;
        PurgeService.approvalWindowForTest = null;
        Assert.isNotNull(PurgeService.getDailyHour());
        Assert.isNotNull(PurgeService.getApprovalWindowHours());
    }

    @IsTest
    static void changingTheRuleSwitchesTheScheduleOff() {
        configure();
        Id policyId = createSimulatedRun(Datetime.now()).Policy__c;

        PurgeController.setSchedule(policyId, true);
        Assert.isTrue(reloadPolicy(policyId).IsScheduled__c);
        Assert.areEqual(UserInfo.getUserId(), reloadPolicy(policyId).ScheduledBy__c);
        Assert.areEqual(
            1,
            [SELECT COUNT() FROM CronTrigger WHERE CronJobDetail.Name = :PurgeService.JOB_NAME WITH SYSTEM_MODE]
        );
        PurgeService.dailyHourForTest = Math.mod(PurgeService.getHour(Datetime.now()) + 5, 24);
        Datetime nextRun = PurgeController.getContext().nextScheduledRun;
        Assert.areEqual(PurgeService.dailyHourForTest, PurgeService.getHour(nextRun));
        Assert.isTrue(nextRun > Datetime.now() && nextRun <= Datetime.now().addHours(24));

        PurgeController.savePolicy(policyId, 'Política', TARGET, 90, 200, filters());
        Assert.isTrue(reloadPolicy(policyId).IsScheduled__c, 'Salvar sem mudar a regra não desativa.');

        PurgeController.savePolicy(policyId, 'Política', TARGET, 120, 200, filters());
        Assert.isFalse(reloadPolicy(policyId).IsScheduled__c, 'Mudar a regra desativa.');
        Assert.isNull(reloadPolicy(policyId).ScheduledBy__c);
    }

    @IsTest
    static void onlyApproversEnableButOperatorsCanDisable() {
        configure();
        assertScheduleFails(createPolicy(), 'Simule');

        Id policyId = createSimulatedRun(Datetime.now()).Policy__c;
        configure(new Set<String>{ PurgeService.APPROVER_PERMISSION }, false);
        assertScheduleFails(policyId, 'Em produção');
        configure(new Set<String>{ PurgeService.OPERATOR_PERMISSION }, true);
        assertScheduleFails(policyId, 'permissão');

        configure();
        PurgeController.setSchedule(policyId, true);
        configure(new Set<String>{ PurgeService.OPERATOR_PERMISSION }, true);
        PurgeController.setSchedule(policyId, false);
        Assert.isFalse(reloadPolicy(policyId).IsScheduled__c);
    }

    private static User createOtherUser() {
        String unique = 'thanos' + Datetime.now().getTime() + '@example.com';
        User other = new User(
            Username = unique,
            Email = unique,
            LastName = 'Outro',
            Alias = 'outro',
            ProfileId = UserInfo.getProfileId(),
            TimeZoneSidKey = 'America/Sao_Paulo',
            LocaleSidKey = 'pt_BR',
            LanguageLocaleKey = 'pt_BR',
            EmailEncodingKey = 'UTF-8'
        );
        System.runAs(new User(Id = UserInfo.getUserId())) {
            insert as system other;
        }
        return other;
    }

    @IsTest
    static void switchingTheScheduleOffDoesNotReleaseTheAuthor() {
        User other = createOtherUser();
        configure();
        Id policyId = createSimulatedRun(Datetime.now()).Policy__c;
        PurgeController.setSchedule(policyId, true);

        configure(new Set<String>{ PurgeService.OPERATOR_PERMISSION, PurgeService.APPROVER_PERMISSION }, false);
        System.runAs(other) {
            PurgeController.setSchedule(policyId, false);
        }
        Assert.areEqual(
            other.Id,
            [SELECT LastModifiedById FROM PurgePolicy__c WHERE Id = :policyId WITH SYSTEM_MODE].LastModifiedById
        );
        assertScheduleFails(policyId, 'Em produção');
    }

    @IsTest
    static void onlyWhoSavedIsBlockedFromEnabling() {
        User other = createOtherUser();
        configure(new Set<String>{ PurgeService.OPERATOR_PERMISSION, PurgeService.APPROVER_PERMISSION }, false);
        Id policyId = createPolicy();

        // O usuário atual é o último a alterar o registro, mas não quem salvou a política.
        PurgeStore.savePolicy(new PurgePolicy__c(Id = policyId, SavedBy__c = other.Id, RuleChangedBy__c = other.Id));
        PurgeStore.saveRun(
            new PurgeRun__c(
                Policy__c = policyId,
                ObjectApiName__c = TARGET,
                Status__c = PurgeService.STATUS_AWAITING_APPROVAL,
                CountedAt__c = Datetime.now()
            )
        );
        PurgeController.setSchedule(policyId, true);
        Assert.isTrue(reloadPolicy(policyId).IsScheduled__c);

    }

    private static void assertAuthors(Id policyId, Id savedBy, Id ruleChangedBy) {
        PurgePolicy__c policy = [
            SELECT SavedBy__c, RuleChangedBy__c
            FROM PurgePolicy__c
            WHERE Id = :policyId
            WITH SYSTEM_MODE
        ];
        Assert.areEqual(savedBy, policy.SavedBy__c);
        Assert.areEqual(ruleChangedBy, policy.RuleChangedBy__c);
    }

    @IsTest
    static void renamingDoesNotReleaseTheAuthor() {
        User other = createOtherUser();
        configure(new Set<String>{ PurgeService.OPERATOR_PERMISSION, PurgeService.APPROVER_PERMISSION }, false);
        Id policyId = createPolicy();

        System.runAs(other) {
            PurgeController.savePolicy(policyId, 'Renomeada', TARGET, 90, 200, filters());
            assertScheduleFails(policyId, 'Em produção');
        }
        assertAuthors(policyId, other.Id, UserInfo.getUserId());
        assertScheduleFails(policyId, 'Em produção');

        System.runAs(other) {
            PurgeController.savePolicy(policyId, 'Renomeada', TARGET, 120, 200, filters());
        }
        assertAuthors(policyId, other.Id, other.Id);
    }

    @IsTest
    static void policyWithoutAuthorsMustBeSavedAgain() {
        User other = createOtherUser();
        configure(new Set<String>{ PurgeService.OPERATOR_PERMISSION, PurgeService.APPROVER_PERMISSION }, false);
        Id policyId = createPolicy();
        PurgeStore.savePolicy(new PurgePolicy__c(Id = policyId, SavedBy__c = null, RuleChangedBy__c = null));
        assertScheduleFails(policyId, 'Não há registro');

        System.runAs(other) {
            PurgeController.savePolicy(policyId, 'Política', TARGET, 90, 200, filters());
        }
        assertAuthors(policyId, other.Id, UserInfo.getUserId());
        assertScheduleFails(policyId, 'Em produção');
    }

    private static PurgePolicy__c scheduledPolicy(String name, Datetime scheduledAt) {
        return new PurgePolicy__c(
            Name = name,
            ObjectApiName__c = TARGET,
            RetentionDays__c = 90,
            BatchSize__c = 200,
            FiltersJson__c = filters(),
            IsScheduled__c = true,
            ScheduledBy__c = UserInfo.getUserId(),
            ScheduledAt__c = scheduledAt
        );
    }

    // Uma política já executada no ciclo, uma pendente e uma ativada depois do início do ciclo.
    private static List<PurgePolicy__c> createCycle(String firstRunStatus) {
        PurgeService.dailyHourForTest = Math.mod(PurgeService.getHour(Datetime.now()) + 23, 24);
        List<PurgePolicy__c> policies = new List<PurgePolicy__c>{
            scheduledPolicy('Interrompida', Datetime.now().addDays(-2)),
            scheduledPolicy('Pendente', Datetime.now().addDays(-2)),
            scheduledPolicy('Nova', Datetime.now())
        };
        PurgeStore.savePolicies(policies);
        if (firstRunStatus != null) {
            PurgeStore.saveRun(
                new PurgeRun__c(
                    Policy__c = policies[0].Id,
                    ObjectApiName__c = TARGET,
                    IsScheduled__c = true,
                    Status__c = firstRunStatus
                )
            );
        }
        return policies;
    }

    @IsTest
    static void interruptedCycleResumesWithTheRemainingPolicies() {
        configure();
        createTargets();
        List<PurgePolicy__c> policies = createCycle(PurgeService.STATUS_CANCELLED);

        Test.startTest();
        new PurgeScheduler().execute(null);
        Test.stopTest();

        Map<Id, PurgeRun__c> runByPolicy = new Map<Id, PurgeRun__c>();
        List<PurgeRun__c> runs = [
            SELECT Policy__c, Status__c, DeletedCount__c, ErrorSummary__c
            FROM PurgeRun__c
            WITH SYSTEM_MODE
        ];
        for (PurgeRun__c run : runs) {
            runByPolicy.put(run.Policy__c, run);
        }
        Assert.areEqual(2, runs.size(), 'A interrompida não se repete e a nova espera o próximo ciclo.');
        PurgeRun__c resumed = runByPolicy.get(policies[1].Id);
        Assert.areEqual(PurgeService.STATUS_COMPLETED, resumed.Status__c, 'Erros: ' + resumed.ErrorSummary__c);
        Assert.areEqual(3, resumed.DeletedCount__c);
        Assert.areEqual(PurgeService.STATUS_CANCELLED, runByPolicy.get(policies[0].Id).Status__c);
    }

    @IsTest
    static void cycleIsNotResumedWhileRunning() {
        configure();
        createCycle(PurgeService.STATUS_DELETING);
        new PurgeScheduler().execute(null);
        Assert.areEqual(1, [SELECT COUNT() FROM PurgeRun__c WITH SYSTEM_MODE]);
    }

    @IsTest
    static void cycleThatNeverStartedIsNotResumed() {
        configure();
        createCycle(null);
        new PurgeScheduler().execute(null);
        Assert.areEqual(0, [SELECT COUNT() FROM PurgeRun__c WITH SYSTEM_MODE]);
    }

    private static void assertRejected(Database.Error[] errors) {
        Assert.areEqual(1, errors.size(), 'A alteração manual deveria ser rejeitada.');
        Assert.isTrue(errors[0].getMessage().contains('app Thanos'), errors[0].getMessage());
    }

    @IsTest
    static void manualChangesAreRejected() {
        configure();
        PurgeRun__c run = createSimulatedRun(Datetime.now());
        String originalQuery = run.Query__c;
        PurgePolicy__c policy = PurgeController.getPolicies()[0];

        run.Query__c = 'SELECT Id FROM Account';
        assertRejected(Database.update(run, false, AccessLevel.SYSTEM_MODE).getErrors());
        assertRejected(Database.delete(run, false, AccessLevel.SYSTEM_MODE).getErrors());
        assertRejected(
            Database.insert(new PurgeRun__c(ObjectApiName__c = TARGET), false, AccessLevel.SYSTEM_MODE).getErrors()
        );
        policy.RetentionDays__c = 1;
        assertRejected(Database.update(policy, false, AccessLevel.SYSTEM_MODE).getErrors());

        Assert.areEqual(
            originalQuery,
            [SELECT Query__c FROM PurgeRun__c WHERE Id = :run.Id WITH SYSTEM_MODE].Query__c
        );
        Assert.areEqual(90, PurgeController.getPolicies()[0].RetentionDays__c);
    }

    @IsTest
    static void wrongObjectNameDoesNotBreakTheOthers() {
        configure();
        PurgeService.allowedObjects.put(
            'NaoExiste__c',
            new PurgeAllowedObject__mdt(ObjectApiName__c = 'NaoExiste__c', MinRetentionDays__c = 90, IsActive__c = true)
        );

        PurgeController.Context context = PurgeController.getContext();
        Assert.areEqual(1, context.objects.size());
        Assert.areEqual(TARGET, context.objects[0].value);
        Assert.areEqual(1, context.configurationErrors.size());
        Assert.isTrue(context.configurationErrors[0].contains('NaoExiste__c'), context.configurationErrors[0]);
    }

    @IsTest
    static void cascadeWarningListsOnlyRelevantChildren() {
        configure();
        String parent = 'HistoricoNotificacao__c';
        PurgeService.allowedObjects = new Map<String, PurgeAllowedObject__mdt>{
            parent => new PurgeAllowedObject__mdt(ObjectApiName__c = parent, MinRetentionDays__c = 90, IsActive__c = true)
        };

        List<String> children = PurgeController.getContext().objects[0].cascadeChildren;
        String businessChild = HistoricoEvento__c.SObjectType.getDescribe().getLabel();
        String platformChild = TopicAssignment.SObjectType.getDescribe().getLabel();
        Assert.isTrue(children.contains(businessChild), String.join(children, ', '));
        Assert.isFalse(children.contains(platformChild), String.join(children, ', '));
    }

    @IsTest
    static void contextAndFieldsRespectPermission() {
        configure();
        PurgeController.Context context = PurgeController.getContext();
        Assert.areEqual(1, context.objects.size());
        Assert.areEqual(90, context.objects[0].minRetentionDays);
        Assert.isFalse(PurgeController.getFields(TARGET).isEmpty());

        configure(new Set<String>(), true);
        Assert.isTrue(PurgeController.getContext().objects.isEmpty());
        try {
            PurgeController.getFields(TARGET);
            Assert.fail('Deveria exigir permissão.');
        } catch (AuraHandledException e) {
            Assert.isTrue(e.getMessage().contains('permissão'), e.getMessage());
        }
    }
}
