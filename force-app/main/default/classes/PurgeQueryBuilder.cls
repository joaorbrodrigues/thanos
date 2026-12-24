/**
 * @description Monta a consulta de expurgo a partir de filtros estruturados.
 *              Nenhum texto do usuário entra na SOQL sem validação de campo, operador e tipo.
 **/
public with sharing class PurgeQueryBuilder {
    private static final Map<String, String> COMPARISONS = new Map<String, String>{
        'eq' => '=',
        'ne' => '!=',
        'lt' => '<',
        'lte' => '<=',
        'gt' => '>',
        'gte' => '>='
    };

    private static final Map<String, String> OPERATOR_LABELS = new Map<String, String>{
        'eq' => 'igual a',
        'ne' => 'diferente de',
        'lt' => 'menor que',
        'lte' => 'menor ou igual a',
        'gt' => 'maior que',
        'gte' => 'maior ou igual a',
        'contains' => 'contém',
        'blank' => 'está vazio',
        'notBlank' => 'não está vazio'
    };

    private static final Set<Schema.DisplayType> TEXT_TYPES = new Set<Schema.DisplayType>{
        Schema.DisplayType.STRING,
        Schema.DisplayType.PICKLIST,
        Schema.DisplayType.EMAIL,
        Schema.DisplayType.PHONE,
        Schema.DisplayType.URL
    };

    private static final Set<Schema.DisplayType> NUMBER_TYPES = new Set<Schema.DisplayType>{
        Schema.DisplayType.INTEGER,
        Schema.DisplayType.DOUBLE,
        Schema.DisplayType.CURRENCY,
        Schema.DisplayType.PERCENT
    };

    public class Filter {
        public String field;
        public String operator;
        public String value;

        public Filter(String field, String operator, String value) {
            this.field = field;
            this.operator = operator;
            this.value = value;
        }
    }

    public static List<Filter> parse(String filtersJson) {
        if (String.isBlank(filtersJson)) {
            return new List<Filter>();
        }
        return (List<Filter>) JSON.deserialize(filtersJson, List<Filter>.class);
    }

    /**
     * @description A data de corte é sempre aplicada e gravada como valor fixo,
     *              para que a exclusão use a mesma janela que foi simulada.
     **/
    public static String build(Schema.DescribeSObjectResult describe, Datetime cutoff, List<Filter> filters) {
        List<String> conditions = new List<String>{ 'CreatedDate < ' + toLiteral(cutoff) };
        Map<String, Schema.SObjectField> fields = describe.fields.getMap();

        for (Filter item : filters) {
            Schema.SObjectField token = String.isBlank(item.field) ? null : fields.get(item.field);
            Schema.DescribeFieldResult field = token == null ? null : token.getDescribe();
            if (field == null || !isSupported(field)) {
                throw new PurgeException('Campo não permitido no filtro: ' + item.field);
            }
            conditions.add(toCondition(field, item));
        }
        return 'SELECT Id FROM ' + describe.getName() + ' WHERE ' + String.join(conditions, ' AND ');
    }

    /**
     * @description Texto dos filtros para exibição; não é usado na consulta.
     **/
    public static String summarize(Map<String, Schema.SObjectField> fields, List<Filter> filters) {
        List<String> parts = new List<String>();
        for (Filter item : filters) {
            Schema.SObjectField token = String.isBlank(item.field) ? null : fields.get(item.field);
            String label = token == null ? item.field : token.getDescribe().getLabel();
            Boolean hasValue = item.operator != 'blank' && item.operator != 'notBlank';
            parts.add(label + ' ' + OPERATOR_LABELS.get(item.operator) + (hasValue ? ' ' + item.value : ''));
        }
        return parts.isEmpty() ? 'Sem filtros adicionais' : String.join(parts, ' e ');
    }

    public static Boolean isSupported(Schema.DescribeFieldResult field) {
        return field.isAccessible() && field.isFilterable() && getKind(field) != null;
    }

    /**
     * @description Tipo simplificado usado pela tela para escolher operadores e o campo de entrada.
     **/
    public static String getKind(Schema.DescribeFieldResult field) {
        Schema.DisplayType fieldType = field.getType();
        if (fieldType == Schema.DisplayType.PICKLIST) {
            return 'picklist';
        }
        if (TEXT_TYPES.contains(fieldType)) {
            return 'text';
        }
        if (NUMBER_TYPES.contains(fieldType)) {
            return 'number';
        }
        if (fieldType == Schema.DisplayType.BOOLEAN) {
            return 'boolean';
        }
        if (fieldType == Schema.DisplayType.DATE) {
            return 'date';
        }
        if (fieldType == Schema.DisplayType.DATETIME) {
            return 'datetime';
        }
        if (fieldType == Schema.DisplayType.REFERENCE || fieldType == Schema.DisplayType.ID) {
            return 'id';
        }
        return null;
    }

    private static String toCondition(Schema.DescribeFieldResult field, Filter item) {
        String name = field.getName();
        String kind = getKind(field);

        if ((item.operator == 'blank' || item.operator == 'notBlank') && kind != 'boolean') {
            return name + (item.operator == 'blank' ? ' = null' : ' != null');
        }
        if (String.isBlank(item.value)) {
            throw new PurgeException('Informe um valor para o filtro do campo ' + field.getLabel() + '.');
        }
        if (item.operator == 'contains' && kind == 'text') {
            String pattern = escape(item.value).replace('%', '\\%').replace('_', '\\_');
            return name + ' LIKE \'%' + pattern + '%\'';
        }

        Boolean isRange = new Set<String>{ 'lt', 'lte', 'gt', 'gte' }.contains(item.operator);
        Boolean allowsRange = new Set<String>{ 'number', 'date', 'datetime' }.contains(kind);
        if (!COMPARISONS.containsKey(item.operator) || (isRange && !allowsRange)) {
            throw new PurgeException('Operador inválido para o campo ' + field.getLabel() + '.');
        }
        return name + ' ' + COMPARISONS.get(item.operator) + ' ' + toLiteral(field, kind, item.value);
    }

    private static String toLiteral(Schema.DescribeFieldResult field, String kind, String value) {
        try {
            if (kind == 'number') {
                return Decimal.valueOf(value).toPlainString();
            }
            if (kind == 'boolean') {
                if (value != 'true' && value != 'false') {
                    throw new PurgeException('Valor booleano inválido.');
                }
                return value.toLowerCase();
            }
            if (kind == 'date') {
                Date parsed = (Date) JSON.deserialize(JSON.serialize(value), Date.class);
                return Datetime.newInstanceGmt(parsed, Time.newInstance(0, 0, 0, 0)).formatGmt('yyyy-MM-dd');
            }
            if (kind == 'datetime') {
                return toLiteral((Datetime) JSON.deserialize(JSON.serialize(value), Datetime.class));
            }
            if (kind == 'id') {
                return '\'' + String.valueOf(Id.valueOf(value)) + '\'';
            }
        } catch (Exception e) {
            throw new PurgeException('Valor inválido para o campo ' + field.getLabel() + ': ' + value);
        }
        return '\'' + escape(value) + '\'';
    }

    private static String toLiteral(Datetime value) {
        return value.formatGmt('yyyy-MM-dd\'T\'HH:mm:ss\'Z\'');
    }

    // String.escapeSingleQuotes não trata a barra invertida, que permitiria sair do literal.
    private static String escape(String value) {
        return value.replace('\\', '\\\\').replace('\'', '\\\'');
    }
}
