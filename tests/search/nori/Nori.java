import java.nio.file.*;
import java.util.*;
import org.apache.lucene.analysis.ko.KoreanAnalyzer;
import org.apache.lucene.document.*;
import org.apache.lucene.index.*;
import org.apache.lucene.search.*;
import org.apache.lucene.store.ByteBuffersDirectory;
import org.apache.lucene.util.QueryBuilder;

class Nori {
  public static void main(String[] args) throws Exception {
    try (var analyzer = new KoreanAnalyzer(); var directory = new ByteBuffersDirectory()) {
      try (var writer = new IndexWriter(directory, new IndexWriterConfig(analyzer))) {
        for (String line : Files.readAllLines(Path.of("corpus.tsv"))) {
          String[] fields = line.split("\t");
          var doc = new Document();
          doc.add(new StoredField("id", fields[0]));
          doc.add(new TextField("body", fields[1], Field.Store.NO));
          writer.addDocument(doc);
        }
      }
      try (var reader = DirectoryReader.open(directory)) {
        var searcher = new IndexSearcher(reader);
        searcher.setQueryCache(null);
        var builder = new QueryBuilder(analyzer);
        var queries = Files.readAllLines(Path.of("queries.tsv"));
        for(int pass=0;pass<25;pass++) for(String line:queries){
          String q=line.split("\t")[0];
          long start=System.nanoTime();
          Query query=builder.createBooleanQuery("body",q,BooleanClause.Occur.MUST);
          var ids=new ArrayList<String>();
          if(query!=null) for(var hit:searcher.search(query,30).scoreDocs)
            ids.add(searcher.storedFields().document(hit.doc).get("id"));
          long ns=System.nanoTime()-start;
          if(pass>=5)System.out.println(q+"\t"+ns+"\t"+String.join(",",ids));
        }
      }
    }
  }
}
